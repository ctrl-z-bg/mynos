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

(* A Pi whose firmware takes no tryboot (a Pi 400: mynos-vs3a): config.txt
   names the new system, and config.back beside it is the config.txt to go
   back to, put back as soon as the disk is there (a USB one: some seconds):
   the next restart, whatever its cause, is of the system before. *)
let read f = In_channel.with_open_bin f In_channel.input_all

let given_back () =
  let back = "/mnt/disk0/config.back" and conf = "/mnt/disk0/config.txt" in
  let rec disk n = Sys.file_exists conf || (n > 0 && (Mynos.sleep 1.; disk (n - 1))) in
  disk 60 && Sys.file_exists back
  && (try
        let old = read back in
        Save.with_open_bin conf (fun oc -> output_string oc old);
        if read conf <> old then failwith "config.txt is not what was written";
        Sys.remove back;
        say "config.txt is the one of the system before again";
        true
      with e -> say "config.back: %s" (Printexc.to_string e); true)

let () =
  match Array.to_list Sys.argv with
  | [ _; "ok" ] ->
    Save.with_open_bin ok_file (fun oc -> output_string oc "ok\n");
    say "this system (%s) confirmed: no restart" (Mynos.version ())
  | [ _ ] ->
    if on_trial 30 || given_back () then begin
      let m = minutes () in
      say "this system (%s) is on trial: back to the one before in %d minutes unless confirmed (probation ok)"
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
