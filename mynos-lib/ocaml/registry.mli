(** registry/1, the protocol of the name registry (services/registry, in
    C; mynos-lib/include/mynos_registry.h). Programs use it through
    {!Mynos.register}, {!Mynos.lookup} and {!Mynos.registered} (libmynos);
    this module describes it, and speaks it typed. *)

type _ request =
  | Register : string -> int request      (** a name: a new port, the caller's *)
  | Lookup : string -> int request        (** the port of a name *)
  | List : (string * int * int) list request   (** names, ports, owners *)
  | Keep : string -> unit request
      (** only the caller's children may register it from now on: init's,
          for a service with more than one provider
          (doc/decisions/service-providers.md); with the io privilege *)
  | Unregister : string -> unit request
      (** the name given back, by the process that registered it (ipc
          unimport, mynos-txii); its port stays the caller's, to free *)
  | Allow : int * string list -> unit request
      (** the services a confined namespace may look up (mountd's: the
          profile's; doc/decisions/fence-services.md) *)
  | Opened : (string * int * int) list request
      (** what the users' programs opened to the other users
          ({!Identity.open_port}): names, users' numbers, owners *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val call : 'a request -> 'a
(** @raise Ipc.Remote_error ("not_found", "exists"...) *)
