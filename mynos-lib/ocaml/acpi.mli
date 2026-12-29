(** A PC's ACPI: a request to acpid (services/acpi, ACPICA), which serves
    "acpi/1" as the service [acpi] on a machine whose firmware has ACPI's
    tables (a PC's x86-64 kernel gives them; i386, AArch64: no [acpi]).

    [power_off]: the machine turned off as its firmware says, sleep
    state 5: the firmware's _PTS run, every event (GPE) disabled and its
    status cleared, then S5. A GPE left on and pending woke the BMAX Y11
    at once (an EC's, firing all the while), so init asks acpid first,
    and writes S5 itself only where there is no acpid or it does not
    answer (mynos-gx3x.14.4). *)

(** A part acpid found and serves: [kind] ["battery"], ["ac"], ["lid"],
    ["button"], ["ec"]; its [path] in the namespace (["\\_SB.PCI0.LPCB.EC0"];
    [""] for the fixed power button); its [_HID] (["PNP0C0A"]; ["fixed"]);
    its [state] in a few words (["87%, charging"], ["open"], ["served"]). *)
type part = { kind : string; path : string; hid : string; state : string }

type _ request =
  | Power_off : unit request
  | Parts : part list request
      (** what acpid found (hwsupport); an acpid older than 2026-12-29
          answers ["invalid"] *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val power_off : unit -> unit
(** Returns once acpid has the request; the machine goes off soon after.
    Raises {!Mynos.Error} where there is no [acpi]. *)

val parts : unit -> part list
(** {!Parts}. Raises {!Mynos.Error} where there is no [acpi]. *)
