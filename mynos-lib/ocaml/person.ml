external not_persons : int -> string array -> string option = "caml_mynos_not_persons"

let refused programs pid = not_persons pid (Array.of_list programs)
