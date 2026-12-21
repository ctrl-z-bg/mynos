(** The USB devices over typed IPC ([usb/1]: usbd, in C,
    services/usb/usbd.c; doc/decisions/usb.md). *)

type interface = {
  number : int;
  cls : int;        (** the USB class: 1 audio, 3 HID, 8 storage, 9 a hub... *)
  subclass : int;
  protocol : int;
  holder : int;     (** the process that claimed it; 0 nobody, -1 usbd itself *)
}

type device = {
  id : int;         (** never used again: one plugged in again has another *)
  place : string;   (** its port, through the hubs: ["1.2.1"] *)
  vendor : int;
  product : int;
  dclass : int;     (** the device's class; 0: its interfaces' *)
  speed : string;   (** [low], [full], [high], [super] *)
  name : string;    (** its own, or [""] *)
  interfaces : interface list;
}

type _ request =
  | Devices : (int * device list) request
      (** the devices, and the counter {!Changed} takes *)
  | Changed : int -> int request
      (** waits until a device comes or goes, if none has since that counter *)
  | Configuration : int -> string request
      (** a device's configuration descriptors, as it gave them *)
  | Configuration_at : (int * int) -> string request
      (** a device's configuration by its index (0 the first), in use or not *)
  | Off : unit request
      (** The controllers stopped, their ports given back to the firmware:
          init's alone, at the machine's power-off (a BIOS hung at S5 with
          EHCI running: the Aspire One's). *)

type t

val connect : unit -> t
(** @raise Mynos.Error without usbd (no USB controller). *)

val call : t -> 'a request -> 'a

val class_name : int -> string
(** An interface's class in a word or two. *)
