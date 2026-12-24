(* probation: a system tried once (a Pi's tryboot: pistatd tryboot) given
   back unless confirmed, for a board reached only over the network (the
   Pi 500, Wi-Fi only): if its network or its sshd do not come up, nobody
   can confirm it, and the restart brings back the one before (the
   firmware's config.txt).

   /mnt/disk0/probation holds "VERSION MINUTES" (the version as `version`
   says it, without "MyNOS "). This system, if it is that version, waits
   that long; if the file is still there, it removes it and restarts.
   Removing the file (over ssh, once the new system answers) confirms it.

   Started by init at every boot, last; the disk comes late, so the file is
   looked for during 3 minutes. Another version, or no file: it ends. *)

let file = "/mnt/disk0/probation"

let say fmt = Printf.ksprintf (fun s -> print_endline ("probation: " ^ s)) fmt

let rec look n =
  if Sys.file_exists file then true
  else if n <= 0 then false
  else (Mynos.sleep 5.; look (n - 1))

let () =
  if look 36 then
    match String.split_on_char ' ' (String.trim (In_channel.with_open_bin file In_channel.input_all)) with
    | [ v; m ] when v = Mynos.version () ->
      let minutes = match int_of_string_opt m with Some k when k >= 2 && k <= 60 -> k | _ -> 10 in
      say "this system (%s) is on trial: back to the one before in %d minutes unless %s is removed" v minutes file;
      let until = Mynos.time () +. 60. *. float minutes in
      while Sys.file_exists file && Mynos.time () < until do Mynos.sleep 10. done;
      if Sys.file_exists file then begin
        say "not confirmed: %s removed, restarting (the firmware's config.txt: the system before)" file;
        (try Sys.remove file with Sys_error _ -> ());
        Power.reboot ()
      end else say "confirmed: %s removed" file
    | _ -> ()
