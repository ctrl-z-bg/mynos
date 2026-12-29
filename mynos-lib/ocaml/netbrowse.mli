(** The machines of the local network that share files over SMB (a NAS,
    a Windows or Samba machine: mynos-iydl.6), as a file manager lists
    them: mDNS / DNS-SD's [_smb._tcp] (RFC 6763), and NetBIOS's name
    query and node status (RFC 1002) for older machines. Through netd
    ({!Net}); a second or two. *)

type host = {
  name : string;              (** as the machine calls itself: "synology", "NAS" *)
  address : string;           (** its IPv4 address, dotted *)
  port : int;                 (** SMB's (445) *)
  via : string list;          (** how it was found: "mdns", "netbios" *)
}

val smb_hosts : ?seconds:float -> unit -> host list
(** Every machine that answered within [seconds] (1.5 by default),
    sorted by name; [] without a network. *)

(**/**)

type rr = { rname : string; rtype : int; rdata : string; at : int }
val question : id:int -> string -> int -> string
val records : string -> rr list
val name : string -> int -> string * int
val node_status : string -> (string * int * bool) list
val nb_encode : string -> string
exception Bad
