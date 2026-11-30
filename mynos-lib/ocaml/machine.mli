(** The processor MyNOS runs on. A module of its own, not in {!Mynos}:
    its C primitive (caml_mynos_machine) came after MyNOS 1.0.1, and a
    bytecode program carries the primitives of every module it links, so
    a package that links only [Mynos] still starts on a 1.0.1 (or a
    [v1.x]) system. Link this one only in the system's own programs. *)

val name : unit -> string
(** As uname says: ["i386"], ["x86_64"], ["aarch64"]. *)
