/* x86-64's kernel image (doc/decisions/higher-half.md): linked in the
   kernel's gigabyte at the top, 0xFFFFFFFF80000000 plus its physical
   address, and loaded at the physical one (AT: the segments' physical
   addresses, which QEMU's -kernel and GRUB use). Two segments, code and
   data; the ELF headers in neither (nothing loaded below 2 MB). start.asm
   runs its first instructions at the physical address. */

OUTPUT_FORMAT("elf64-x86-64")
ENTRY(_start)

KOFF = 0xFFFFFFFF80000000;

PHDRS
{
  text PT_LOAD;
  data PT_LOAD;
}

SECTIONS
{
  . = KOFF + 0x200000;
  .text : AT(ADDR(.text) - KOFF) {
    *(.text.boot)          /* the Multiboot headers first (start.asm) */
    *(.text .text.*)
  } :text
  .rodata : AT(ADDR(.rodata) - KOFF) { *(.rodata .rodata.*) } :text
  .eh_frame : AT(ADDR(.eh_frame) - KOFF) { *(.eh_frame) } :text
  . = ALIGN(0x1000);
  .data : AT(ADDR(.data) - KOFF) { *(.data .data.*) } :data
  .bss : AT(ADDR(.bss) - KOFF) { *(.bss .bss.*) *(COMMON) } :data
  /DISCARD/ : { *(.note.GNU-stack) *(.note.gnu.property) }
}
