(* Each thread's processor time and name: see thread_info.mli. *)

type t = { tid : int; cpu_ms : int; name : string }

external threads_raw : int -> (int * int * string) array = "caml_mynos_threads"

let of_process pid =
  Array.to_list (Array.map (fun (tid, cpu_ms, name) -> { tid; cpu_ms; name }) (threads_raw pid))

external set_name : string -> unit = "caml_mynos_set_thread_name"

let shown_name (p : Mynos.process) =
  match List.find_opt (fun t -> t.tid = p.Mynos.p_pid) (of_process p.Mynos.p_pid) with
  | Some { name; _ } when name <> "" -> name
  | _ -> p.Mynos.name
  | exception Mynos.Error _ -> p.Mynos.name
