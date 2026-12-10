(* jsd's OCaml side (doc/decisions/libdom.md, mynos-cizl): linked into jsd
   (jsd.c, JSD_OCAML) with Ariadne's core, its DOM among it, in the 64-bit
   builds. Each page's runtime runs on a domain of its own: a domain's
   calls into OCaml take its own lock, not one shared by all the pages
   (tests/bench/ldom: 4 pages calling at once, 30-200 us a call on one
   lock, 1-9 on domains). *)

external agent_main : nativeint -> unit = "jsd_agent_main"

(* a page's runtime's thread (the runtime's state, jsd.c's): whether it
   was made (OCaml's domains have a limit: 128) *)
let spawn rs = match Domain.spawn (fun () -> agent_main rs) with _ -> true | exception _ -> false

let () =
  ignore (Thread.self ());   (* the threads library: jsd's front thread registers *)
  ignore (Sys.opaque_identity Dom_api.create);   (* Ariadne's core, linked *)
  Callback.register "jsd_spawn" spawn
