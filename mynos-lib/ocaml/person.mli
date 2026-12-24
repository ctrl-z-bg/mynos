(** Whether a program was started by a person, or by another program
    (libmynos's [mynos_notPersons]): for a service that takes something
    only from a person, as an answer (approvalsd) or the keyboard and the
    mouse (vncd). doc/decisions/agents.md, "Who may answer". A module of
    its own: a package built for an older MyNOS does not have its
    primitive. *)

val refused : string list -> int -> string option
(** [refused programs pid]: [None] if process [pid] is one of [programs]
    and every process above it, up to init, is a shell, ssh's server or a
    program of the session, which start what their person types or clicks;
    or if it is init itself. Else who it is, for the message. *)
