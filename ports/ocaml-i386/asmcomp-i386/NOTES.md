# Supported platforms

Intel and AMD x86 processors in 32-bit mode.
The baseline is the 80486, also known as `i486`.
(Debian's baseline is now the Pentium 1.)

In OCaml versions 3.09.2 to 4.08, MacOS was supported by this port.  Support
was removed in OCaml 4.09.

Floating-point architecture: x87.
(SSE2 not available in Debian's baseline.)

Operating systems: Linux, BSD, MS Windows.

Debian architecture name: `i386`

# Reference documents

* Instruction set architecture:
  any Intel or AMD manual of the last 20 years.
* ELF application binary interface:
  _System V Application Binary Interface,
   Intel386 Architecture Processor Supplement_

## OCaml 5 (the i386 strand)

4.14's backend, brought to OCaml 5.5 outside the official sources:

* OCaml code runs on its own stacks (fibers); every C call switches to
  the system stack (`Caml_state->c_stack`), copying the arguments there
  from the outgoing slots. Calls without allocation are inline; the
  others go through `caml_c_call` (eax: function, ecx: bytes of args).
* The domain state is the thread-local `caml_state`, read with a
  `%gs`-relative load (local-exec TLS; the x86 printer has no segment
  overrides, so the 0x65 prefix is emitted as a byte).
* Extra arguments ("Domainstate" slots) live in `caml_extra_params`, a
  thread-local array in i386.S: 4.14's global would be shared by domains.
* young_ptr stays in memory, as in 4.14.
* Stack checks in prologues use %ebp, never an argument register.
* Floats stay on the x87 stack; `Proc.regs_are_volatile` is back in the
  generic passes (patch 04).
