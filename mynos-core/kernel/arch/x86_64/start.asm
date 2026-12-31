; MyNOS on x86-64 (doc/decisions/x86-64.md): the first instructions.
;
; GRUB and QEMU start a multiboot kernel in 32-bit protected mode, paging
; off: Multiboot 1 (QEMU's -kernel, GRUB on a PC's BIOS) or Multiboot2
; (GRUB under UEFI: the firmware's framebuffer, its memory map, ACPI's
; RSDP; mynos-gx3x.1). Here, still in 32 bits: the first page tables, PAE,
; long mode, paging; then a jump to 64-bit code and to C (boot.c makes
; Multiboot2's information Multiboot 1's form).
;
; The first page tables, in the kernel's own memory (.bss: under UEFI,
; GRUB may have put the modules or its information anywhere low):
;   boot_pml4       PML4: entry 0 the low 1 GB, entry 256 the direct map
;   boot_pdpt_low   PDPT of the low half: entry 0 -> boot_pd_low
;   boot_pd_low     PD: the first 1 GB, identity-mapped in 2 MB pages (the
;                   kernel at 2 MB, as on the i386)
;   boot_pdpt_high  PDPT of the direct map (0xFFFF800000000000): 4 entries
;   boot_pd_high    4 PDs: the first 4 GB of physical memory, in 2 MB pages

[BITS 32]
section .text.boot
extern mynos_main
extern x86_64_boot_info
global _start

MB_MAGIC equ 0x1BADB002
MB_FLAGS equ 3                   ; pages aligned, memory information
align 4
	dd MB_MAGIC, MB_FLAGS, -(MB_MAGIC + MB_FLAGS)

; Multiboot2's header (in the first 32 KB, 8-aligned): a linear
; framebuffer, any size (UEFI's GOP has no text mode), the modules
; page-aligned
MB2_MAGIC equ 0xE85250D6
align 8
mb2_header:
	dd MB2_MAGIC, 0, mb2_header_end - mb2_header
	dd -(MB2_MAGIC + (mb2_header_end - mb2_header))
	align 8
	dw 5, 0                          ; framebuffer: width, height, depth
	dd 20, 0, 0, 32                  ; (0: the firmware's own)
	align 8
	dw 6, 0                          ; modules page-aligned
	dd 8
	align 8
	dw 0, 0                          ; the end
	dd 8
mb2_header_end:

PML4      equ boot_pml4
PDPT_LOW  equ boot_pdpt_low
PD_LOW    equ boot_pd_low
PDPT_HIGH equ boot_pdpt_high
PD_HIGH   equ boot_pd_high          ; four of them
PDPT_K    equ boot_pdpt_k         ; the kernel's gigabyte, at the top
PRESENT_RW equ 3
HUGE      equ 0x80              ; a 2 MB page

; The image is linked at KOFF + its physical address (the kernel's
; gigabyte at the top: doc/decisions/higher-half.md) and loaded at the
; physical one: until paging is on, and in its first 64-bit instructions,
; the code runs at the physical address, so it names its own data by P().
; The boot's tables map the first gigabyte twice: at its own address (the
; boot's identity map, for these first instructions and boot.c, gone at
; mm.c's switch) and at KOFF (PML4[511], PDPT[510]: the same directory).
KOFF      equ 0xFFFFFFFF80000000
%define P(x) ((x) - KOFF)

_start:
	cli
	mov	esp, P(boot_stack_top)
	mov	esi, ebx                ; the multiboot information
	mov	edi, eax                ; its magic
	mov	[P(mb_magic)], eax
	mov	[P(mb_info)], ebx

	; clear the tables: 8 pages
	push	edi
	mov	edi, P(PML4)
	mov	ecx, 9 * 1024           ; the nine tables below, in a row
	xor	eax, eax
	rep stosd
	pop	edi

	mov	dword [P(PML4)], P(PDPT_LOW) + PRESENT_RW
	mov	dword [P(PML4) + 256 * 8], P(PDPT_HIGH) + PRESENT_RW
	mov	dword [P(PML4) + 511 * 8], P(PDPT_K) + PRESENT_RW
	mov	dword [P(PDPT_LOW)], P(PD_LOW) + PRESENT_RW
	mov	dword [P(PDPT_K) + 510 * 8], P(PD_LOW) + PRESENT_RW

	; the low 1 GB, identity
	mov	ecx, 0
.low:	mov	eax, ecx
	shl	eax, 21
	or	eax, PRESENT_RW | HUGE
	mov	[P(PD_LOW) + ecx * 8], eax
	inc	ecx
	cmp	ecx, 512
	jne	.low

	; the direct map: 4 PDPT entries, 4 x 512 pages of 2 MB
	mov	ecx, 0
.pdpt:	mov	eax, ecx
	shl	eax, 12
	add	eax, P(PD_HIGH) + PRESENT_RW
	mov	[P(PDPT_HIGH) + ecx * 8], eax
	inc	ecx
	cmp	ecx, 4
	jne	.pdpt
	mov	ecx, 0
.high:	mov	eax, ecx                ; page number, in 2 MB
	shl	eax, 21
	or	eax, PRESENT_RW | HUGE
	mov	[P(PD_HIGH) + ecx * 8], eax
	mov	eax, ecx                ; the high half of the address
	shr	eax, 11
	mov	[P(PD_HIGH) + ecx * 8 + 4], eax
	inc	ecx
	cmp	ecx, 2048
	jne	.high

	mov	eax, cr4
	or	eax, 1 << 5             ; PAE
	mov	cr4, eax
	mov	eax, P(PML4)
	mov	cr3, eax
	mov	ecx, 0xC0000080         ; EFER
	rdmsr
	or	eax, 1 << 8             ; long mode
	wrmsr
	mov	eax, cr0
	or	eax, (1 << 31) | 1      ; paging, protection
	mov	cr0, eax

	lgdt	[P(gdt64_ptr)]
	jmp	0x08:P(long_mode)

[BITS 64]
long_mode:                              ; (still at the physical address)
	mov	rax, high_half
	jmp	rax
high_half:
	mov	ax, 0x10
	mov	ds, ax
	mov	es, ax
	mov	ss, ax
	xor	ax, ax
	mov	fs, ax
	mov	gs, ax
	mov	rsp, boot_stack_top
	; the boot's information in Multiboot 1's form, the memory's size
	; set (boot.c): x86_64_boot_info(magic, information)
	mov	edi, [rel mb_magic]
	mov	esi, [rel mb_info]
	call	x86_64_boot_info
	; mynos_main(multiboot information)
	mov	rdi, rax
	call	mynos_main
.halt:	cli
	hlt
	jmp	.halt

section .data
align 16
gdt64:
	dq 0
	dq 0x00AF9A000000FFFF           ; kernel code, 64 bits
	dq 0x00CF92000000FFFF           ; kernel data
gdt64_ptr:
	dw $ - gdt64 - 1
	dd P(gdt64)                     ; (physical: until gdt.c's own)

global _asm_global_mem_size
_asm_global_mem_size:			dd 0
mb_magic:				dd 0
mb_info:				dd 0
global _asm_last_kernel_page_dir_entry_used
_asm_last_kernel_page_dir_entry_used:	dd 510
global _asm_first_free_physical_page_address
_asm_first_free_physical_page_address:	dd 0x400000

section .bss
align 4096
global boot_pml4
boot_pml4:	resb 4096
boot_pdpt_low:	resb 4096
boot_pd_low:	resb 4096
boot_pdpt_high:	resb 4096
global boot_pd_high
boot_pd_high:	resb 4 * 4096
boot_pdpt_k:	resb 4096
align 16
boot_stack:
	resb 16384
boot_stack_top:
