(** Files written so that a failure is known (mynos-5vxi).

    OCaml's [Out_channel.with_open_bin] and its like drop an error of the
    close, and what a program wrote may be all in the channel's buffer till
    then: on a full disk, or one that refuses, the file is empty and the
    program goes on as if it were saved. *)

val with_open_bin : string -> (out_channel -> 'a) -> 'a
val with_open_text : string -> (out_channel -> 'a) -> 'a
val with_open_gen : open_flag list -> int -> string -> (out_channel -> 'a) -> 'a
(** As [Out_channel]'s, but for an error of the last write or of the close.
    @raise Sys_error *)

val file : string -> (out_channel -> unit) -> unit
(** For what a person would miss: a file is replaced only by a whole new one.
    It is written beside, as [PATH.new~], and takes the old one's place, its
    mode and owner; if that fails the old file is as it was, and a new one is
    not there. (In its place, as {!with_open_bin}: a symbolic link, a file of
    more names, a folder where no other file may be made, a service that does
    not say what is there: [/etc/secrets].)
    @raise Sys_error *)

val text : string -> string -> unit
(** {!file} of a text. *)
