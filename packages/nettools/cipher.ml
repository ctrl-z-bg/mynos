(* The runtime's ChaCha20 and Poly1305 in C (mynos-runtime/crypto_stubs.c),
   called by name if it has them (its capabilities: mynos-lib/ocaml/caps.ml,
   whose words these are); chacha20.ml and poly1305.ml do without else. *)

external has : string -> bool = "caml_mynos_has_primitive"
external call2 : string -> 'a -> 'b -> 'r = "caml_mynos_call_primitive2"
external call3 : string -> 'a -> 'b -> 'c -> 'r = "caml_mynos_call_primitive3"
