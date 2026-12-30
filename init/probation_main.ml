(* probation: a system tried once (a Pi's tryboot: pistatd tryboot) given
   back unless confirmed, for a board reached only over the network (the
   Pi 500, Wi-Fi only; the owner away): if its network, its sshd or even
   its disk do not come up, nobody can confirm it, and the restart brings
   back the one before (the firmware's config.txt).

     probation        (init, at every boot, last) on a tryboot boot, a
                      restart after 10 minutes unless confirmed; else it
                      ends at once
     probation ok     confirm this system (over ssh, once it answers)

   On trial: the firmware says so (its device tree's
   /chosen/bootloader/tryboot, through pistatd's on_trial). The
   confirmation is a file in /tmp, in memory: nothing on the disk is
   needed either way. The minutes: /mnt/disk0/probation (or /boot's), if it is there
   and holds a number from 2 to 60. *)

let ok_file = "/tmp/probation.ok"

let say fmt = Printf.ksprintf (fun s -> print_endline ("probation: " ^ s)) fmt

(* (pistatd starts last too: asked during a minute) *)
let rec on_trial n =
  match Pistat.on_trial () with
  | Some b -> b
  | None -> if n <= 0 then false else (Mynos.sleep 2.; on_trial (n - 1))

let minutes () =
  let f = if Sys.file_exists "/boot/probation" then "/boot/probation" else "/mnt/disk0/probation" in
  match In_channel.with_open_bin f In_channel.input_all with
  | s -> (match int_of_string_opt (String.trim s) with Some k when k >= 2 && k <= 60 -> k | _ -> 10)
  | exception Sys_error _ -> 10

let () =
  match Array.to_list Sys.argv with
  | [ _; "ok" ] ->
    Save.with_open_bin ok_file (fun oc -> output_string oc "ok\n");
    say "this system (%s) confirmed: no restart" (Mynos.version ())
  | [ _ ] ->
    if on_trial 30 then begin
      let m = minutes () in
      say "this system (%s) is on trial (the firmware's tryboot): back to the one before in %d minutes unless confirmed (probation ok)"
        (Mynos.version ()) m;
      (* (since boot: a Pi 4 has no clock of its own, and the network's time,
         set meanwhile, was past the ten minutes at once: mynos-rcry) *)
      let until = Mynos.uptime () +. 60. *. float m in
      while not (Sys.file_exists ok_file) && Mynos.uptime () < until do Mynos.sleep 5. done;
      if Sys.file_exists ok_file then say "confirmed"
      else begin
        say "not confirmed in %d minutes: restarting (the firmware's config.txt: the system before)" m;
        Power.reboot ()
      end
    end
  | _ -> prerr_endline "usage: probation [ok]"; exit 2
