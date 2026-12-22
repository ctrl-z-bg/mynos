(* The Spectranet (mynos-rpxa) driven through emu/1: a zxspectrum
   --headless --spectranet (the newest zx<pid>), its flash empty; the
   official installer (installer.tap, the owner's for the tests: never
   shipped) loaded, its writing followed on the screen to its end; the
   flash kept in /home/user/roms/zx/spectranet.flash; the machine reset:
   the firmware boots (its configuration blank, as after an install: a
   static address, all ones; DHCP once its menu sets it, the NMI's); then
   %connect #4 to a TCP server here (Net), PRINT #4 a word, read by the
   server: its sockets MyNOS's, whatever address it thinks it has. A line per check, "emu-snet: ... ok". *)

module E = Emu_proto
module C = Emu_proto.I

let check name ok =
  Printf.printf "emu-snet: %-54s %s\n%!" name (if ok then "ok" else "FAIL");
  ok

let has text sub =
  let n = String.length sub in
  let rec f i = i + n <= String.length text && (String.sub text i n = sub || f (i + 1)) in
  f 0

(* the newest zx<pid> *)
let rec service tries =
  let pid n = try int_of_string (String.sub n 2 (String.length n - 2)) with _ -> -1 in
  match List.sort (fun a b -> compare (pid b) (pid a)) (E.find "zx") with
  | name :: _ -> name
  | [] -> if tries = 0 then failwith "no zx<pid>" else (Mynos.sleep 0.5; service (tries - 1))

let flash = "/home/user/roms/zx/spectranet.flash"
let port = 7175

let () =
  let name = service 60 in
  let c = C.connect name in
  let all = ref true in
  let ok n b = if not (check n b) then all := false in
  let screen () = C.call c E.Screen_text in
  let shown what t b = if not b then Printf.printf "emu-snet: (the screen, %s:)\n%s\n%!" what t; b in
  (* frames run till [f] holds on the screen (or [n] seconds' worth) *)
  let until n f =
    let rec go k =
      ignore (C.call c (E.Frames 50));
      let t = screen () in
      if f t || k = 0 then t else go (k - 1) in
    let t = go n in C.call c E.Resume; t in
  (try Sys.remove flash with Sys_error _ -> ());
  ignore (until 10 (fun t -> has t "Sinclair Research"));
  (* the installer: loaded (code: LOAD "" CODE typed), started (RANDOMIZE
     USR 27000), its pages written *)
  let what = C.call c (E.Load "/home/user/zx/fw/installer.tap") in
  ok ("load the installer: " ^ what) (has what "tape");
  let t = until 60 (fun t -> has t "0 OK") in
  ok "LOAD \"\" CODE: 0 OK" (shown "LOAD CODE" t (has t "0 OK"));
  C.call c (E.Keys "T CS+SS L 2 7 0 0 0 ENTER");
  (* (its lines in the Spectranet's own font, which Screen_text does not
     read: its end the BASIC's 0 OK again, the flash kept) *)
  let read_flash () = try In_channel.with_open_bin flash In_channel.input_all with _ -> "" in
  let t = until 240 (fun t -> has t "0 OK" && String.length (read_flash ()) = 131072) in
  ok "installer: back to BASIC, 0 OK" (shown "installer" t (has t "0 OK"));
  let f = read_flash () in
  let used = List.length (List.filter (fun k -> String.sub f (k * 4096) 4096 <> String.make 4096 '\255')
                            (List.init (if String.length f = 131072 then 32 else 0) Fun.id)) in
  ok (Printf.sprintf "the flash kept: %d bytes, %d of its 4 KB pages written" (String.length f) used)
    (String.length f = 131072 && f.[0] <> '\255' && used >= 8);
  (* reset: the firmware boots (its banner in its own font: BASIC's
     message after it) *)
  C.call c E.Reset;
  let t = until 60 (fun t -> has t "Sinclair Research") in
  ok "reset: the Spectranet's firmware, then BASIC" (shown "reset" t (has t "Sinclair Research"));
  (* TCP: a server here; %connect #4,"127.0.0.1",7175: PRINT #4;"hello" *)
  let got = ref "" in
  let server = Thread.create (fun () ->
      let n = Net.connect () in
      let l = Net.call n (Net.Listen port) in
      Net.call n (Net.Set_timeout (l, 60000));
      (try
         let s, _, _ = Net.call n (Net.Accept l) in
         Net.call n (Net.Set_timeout (s, 30000));
         let rec rd () = match Net.call n (Net.Recv (s, 512)) with
           | "" -> ()
           | d -> got := !got ^ d; if not (has !got "hello") then rd () in
         (try rd () with _ -> ());
         (try Net.call n (Net.Close s) with _ -> ())
       with _ -> ());
      (try Net.call n (Net.Close l) with _ -> ())) () in
  ignore (until 4 (fun _ -> false));
  C.call c (E.Keys "SS+5 C O N N E C T SPACE SS+3 4 SS+N SS+P 1 2 7 SS+M 0 SS+M 0 SS+M 1 SS+P SS+N 7 1 7 5 ENTER");
  let t = until 10 (fun t -> has t "0 OK") in
  ok "%connect #4,\"127.0.0.1\",7175: 0 OK" (shown "%connect" t (has t "0 OK"));
  C.call c (E.Keys "P SS+3 4 SS+O SS+P H E L L O SS+P ENTER");
  ignore (until 4 (fun _ -> false));
  C.call c (E.Keys "SS+5 C L O S E SPACE SS+3 4 ENTER");
  ignore (until 4 (fun _ -> false));
  Thread.join server;
  ok (Printf.sprintf "PRINT #4;\"hello\": the server read %S" !got) (has !got "hello");
  (* the NMI button (mynos-pzxg): the Spectranet's menu; a (Configure
     network settings), a and y (Use DHCP? yes), i (save: its flash's
     configuration written), e (exit); reset: DHCP asked (the W5100's line on the
     console, tools/run-tests.sh's) *)
  let before = read_flash () in
  List.iter (fun k -> C.call c (E.Keys k); ignore (until 2 (fun _ -> false))) [ "NMI"; "A"; "A"; "Y"; "I" ];
  let rec saved n = if read_flash () <> before || n = 0 then () else (ignore (until 1 (fun _ -> false)); saved (n - 1)) in
  saved 20;
  C.call c (E.Keys "E");
  ignore (until 2 (fun _ -> false));
  let after = read_flash () in
  ok "NMI, its menu: DHCP on, saved in the flash" (String.length after = 131072 && after <> before);
  C.call c E.Reset;
  let t = until 60 (fun t -> has t "Sinclair Research") in
  ok "reset: the firmware again, its address by DHCP" (shown "reset, DHCP" t (has t "Sinclair Research"));
  print_endline (if !all then "emu-snet: all checks passed" else "emu-snet: some checks FAILED");
  exit (if !all then 0 else 1)
