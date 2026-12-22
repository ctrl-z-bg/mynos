(* Net on the host (tests/zeta/run.sh's run_zx and run_rom): no network.
   The Spectrum's W5100 (packages/retro/w5100.ml) is built with it there;
   its sockets' calls fail, as with no network. *)
type config = { mac : string; address : string; netmask : string; gateway : string; dns : string }
type _ request =
  | Config : config request
  | Connect : string * int -> int request
  | Listen : int -> int request
  | Accept : int -> (int * string * int) request
  | Send : int * string -> int request
  | Recv : int * int -> string request
  | Close : int -> unit request
  | Udp_bind : int -> int request
  | Send_to : int * string * int * string -> int request
  | Recv_from : int * int -> (string * int * string) request
type t = unit
let connect ?service:_ () = ()
let call : type a. t -> a request -> a = fun () _ -> failwith "no network (run_zx)"
