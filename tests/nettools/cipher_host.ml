(* packages/nettools/cipher.ml on the host: mynos-runtime/crypto_stubs.c,
   linked in *)
external chacha20 : string -> Bytes.t -> string -> string = "caml_mynos_chacha20"
external poly1305 : string -> string -> string = "caml_mynos_poly1305"
let has n = n = "caml_mynos_chacha20" || n = "caml_mynos_poly1305"
let call2 _ a b = Obj.magic (poly1305 (Obj.magic a) (Obj.magic b))
let call3 _ a b c = Obj.magic (chacha20 (Obj.magic a) (Obj.magic b) (Obj.magic c))
