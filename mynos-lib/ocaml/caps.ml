(* Caps: the runtime's capabilities. A program asks the MyNOS it runs on
   whether it has a primitive, and calls it by name, instead of naming it
   at link time: code linked for a release's primitives (a package) uses
   later ones where they are and does without them elsewhere (the
   runtime's caml_mynos_has_primitive, caml_mynos_call_primitiveN).

   Not in mynos.cma until a release has these primitives in its list: the
   system's own programs link caps.cmo (as display_buffers.cmo); from that
   release on, library modules use it directly. *)

external has : string -> bool = "caml_mynos_has_primitive"

(* (unchecked types: the primitive's own; up to four arguments) *)
external call1 : string -> 'a -> 'r = "caml_mynos_call_primitive1"
external call2 : string -> 'a -> 'b -> 'r = "caml_mynos_call_primitive2"
external call3 : string -> 'a -> 'b -> 'c -> 'r = "caml_mynos_call_primitive3"
external call4 : string -> 'a -> 'b -> 'c -> 'd -> 'r = "caml_mynos_call_primitive4"
