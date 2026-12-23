(* A shell's jobs: see jobs.mli. *)

type state = Ended of Mynos.status | Stopped

external signal_raw : int -> int -> bool -> unit = "caml_mynos_signal"
external wait_raw : int -> int = "caml_mynos_wait_job"

let sigint = 2 and sigkill = 9 and sigterm = 15 and sigcont = 18 and sigstop = 19

let signal pid s = signal_raw pid s false
let interrupt pid = signal_raw pid sigint true
let kill pid = signal_raw pid sigkill true
let stop pid = signal_raw pid sigstop true
let continue pid = signal_raw pid sigcont true
let resized pid = signal_raw pid 28 true

let wait pid =
  let s = wait_raw pid in
  if s land 0xff = 0x7f then Stopped
  else if s land 0x7f = 0 then Ended (Mynos.Exited ((s lsr 8) land 0xff))
  else Ended (Mynos.Signaled (s land 0x7f))

(* process groups (doc/decisions/groups.md) *)
external group_raw : int -> int -> int -> int = "caml_mynos_group"
let group pid = group_raw 0 pid 0
let session pid = group_raw 1 pid 0
let set_group pid g = group_raw 2 pid g >= 0
let in_front ~foreground pid =
  foreground >= 0 || pid <= 0 || (match group pid with g -> g <= 1 || g = -foreground)
let has_group ~session:s g =
  g > 1 && List.exists (fun (p : Mynos.process) -> group p.p_pid = g && session p.p_pid = s)
    (try Mynos.processes () with Mynos.Error _ -> [])
let signal_group g s = try signal_raw (-g) s true with Mynos.Error _ -> ()

let is_stopped pid = Mynos.process_flags pid land 0x400 <> 0
