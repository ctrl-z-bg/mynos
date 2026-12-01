(* Each thread's processor time and name: see thread_info.mli. *)

type t = { tid : int; cpu_ms : int; name : string }

external threads_raw : int -> (int * int * string) array = "caml_mynos_threads"

let of_process pid =
  Array.to_list (Array.map (fun (tid, cpu_ms, name) -> { tid; cpu_ms; name }) (threads_raw pid))

external set_name : string -> unit = "caml_mynos_set_thread_name"
