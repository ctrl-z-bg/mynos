/* MyNOS on AArch64: linked at 2 MB of the kernel's gigabyte, at the top
   (KOFF + MyNOS's physical: doc/decisions/higher-half.md), loaded at
   RAM's 2 MB (RAM_BASE, the linker's --defsym: 0x40000000 on QEMU virt,
   0 on a Raspberry Pi); QEMU starts the physical entry. start.S runs at
   the physical address until the MMU is on (its code is PC-relative) */
ENTRY(_start_phys)
KOFF = 0xFFFFFFFF80000000;
SECTIONS
{
  . = KOFF + 0x200000;
  _kernel_start = .;
  .text : AT(RAM_BASE + 0x200000) { *(.text.boot) *(.text .text.*) }
  .rodata : { *(.rodata .rodata.*) }
  .data : { *(.data .data.*) }
  . = ALIGN(4096);
  .bss : { __bss_start = .; *(.bss .bss.*) *(COMMON) . = ALIGN(16); __bss_end = .; }
  _kernel_end = .;
  _start_phys = _start - KOFF + RAM_BASE;
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}
