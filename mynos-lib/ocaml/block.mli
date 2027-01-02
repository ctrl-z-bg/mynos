(** Block devices (disk drivers such as [ata0]): sectors of 512 bytes,
    over typed IPC ({!Ipc}, protocol ["block/1"]).

    From the toplevel:
    {[
      let d = Block.connect ();;
      Block.call d Block.Info;;             (* - : int = 131072 *)
      Block.call d (Block.Read (0, 1));;    (* the first sector *)
    ]} *)

val sector : int
(** 512 *)

val max_count : int
(** Sectors per request (32): {!read} and {!write} split larger ones. *)

(** {2 The protocol} *)

type _ request =
  | Info : int request
      (** the size of the device, in sectors *)
  | Read : int * int -> string request
      (** [Read (lba, count)]: [count] sectors (1 to [max_count]) *)
  | Write : int * string -> unit request
      (** [Write (lba, bytes)]: a whole number of sectors, at most
          [max_count] *)
  | Flush : unit request
      (** the device's cache to its medium: [ata] does it by itself half
          a second after the last write; [init] asks before the power
          goes *)
  | Model : string request
      (** what the device is, as it names itself: a USB drive's product
          (umsd), an ATA disk's model (ata); [""] if it does not say. A
          driver from before this request refuses it (the imager,
          mynos-36y6.2, then names the device by its service) *)
  | Eject : unit request
      (** the drive let go, to be taken out: its cache written, its motor
          stopped, no request answered until it is plugged in again (umsd);
          its file service asks (fs/1's [Finish]). Others refuse it *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

(** {2 Clients} *)

type t
(** A block device. *)

val connect : ?service:string -> unit -> t
(** The device served by [service] (["ata0"] by default). *)

val call : t -> 'a request -> 'a
(** One request. Raises {!Ipc.Remote_error} when the driver refuses it. *)

val sectors : t -> int
(** Its size, in sectors. *)

val read : t -> int -> int -> string
(** [read dev lba count], in requests of at most [max_count] sectors.
    Raises [Failure] when the driver refuses a request. *)

val write : t -> int -> string -> unit
(** [write dev lba bytes]: [bytes] is a whole number of sectors. *)

(** {2 Drivers} *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

val serve : string -> handler -> 'b
(** Register a block service under this name and answer its requests: those
    of the system's namespace. A program in another one (an agent's task, any
    confined program) is refused, ["denied: ..."]: the sectors are all the
    files, also those the file services do not show it. *)

val answer : ?caller:Ipc.caller -> handler -> string -> string
(** For tests: the reply to a request message. *)

val request_message : 'a request -> string
val read_reply : string -> 'a request -> 'a

val flush : t -> unit
(** {!Flush}. *)
