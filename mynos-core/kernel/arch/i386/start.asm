;  MyNOS
;  Copyright (C) 2002
;  MyNOS team (http://sourceforge.net/projects/mynos/)
;
;  This program is free software; you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation; either version 2 of the License, or
;  (at your option) any later version.
;
;  This program is distributed in the hope that it will be useful,
;  but WITHOUT ANY WARRANTY; without even the implied warranty of
;  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;  GNU General Public License for more details.
;
;  You should have received a copy of the GNU General Public License
;  along with this program; if not, write to the Free Software
;  Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.

[BITS 32]			; this isn't DOS! ;-)
extern mynos_main		; the real main is not in this file
extern __bss_start		; the linker's: where the BSS starts...
extern _end			; ...and where it ends
extern boot_info_global		; for soft reset


;;; the bottom of each process linear memory will be aliased with
;;; kernel linear memory. This is the last index used in page directory
%define	KLAST_PAGE_DIR_ENTRY_USED	255	; 255 = 1GB

;;; this is the last valid index for page directory
%define	KLAST_PAGE_DIR_INDEX		1023
		
;;; last linear page frame will be mapped here
%define KERNEL_PAGE_DIR			0x100000

;;; some statically allocated page tables
%define KERNEL_FIRST_PAGE_TABLE		0x101000
%define KERNEL_LAST_BUT_ONE_PAGE_TABLE	0x102000
%define KERNEL_LAST_PAGE_TABLE		0x103000	; reserved to map
							; page tables

;;; some statically allocated page frames
%define KERNEL_STACK_PAGE		0x104000

%define KERNEL_FIRST_FREE_PHY_PAGE	0x400000; 0x105000 ELF

;;; flags in page table entries
%define FLAG_PAGE_PRESENT		0x3	; present and writable: the
					; kernel's writes respect R/W (CR0.WP)

%define FOUR_K				0x1000
%define ONE_M				0x100000

;;; SOME USEFULL MACROS
;;; this macro calculate the linear address of a table entry
%define PTABLE_ENTRY(base, index)	(base) + (index)*4
%define ASM	  1

;;; this macro puts a new entry in the page directory
%macro NEW_ENTRY_IN_PAGE_DIR 2	; (index, page address)
  	mov	eax, %2
  	or	eax, FLAG_PAGE_PRESENT
	mov	edi, PTABLE_ENTRY(KERNEL_PAGE_DIR, %1)
  	mov	[edi], eax
%endmacro

;;; LET'S START!

global	_start
    MULTIBOOT_PAGE_ALIGN   equ 1<<0
    MULTIBOOT_MEMORY_INFO  equ 1<<1

    MULTIBOOT_HEADER_MAGIC equ 0x1BADB002
    ; a video mode wanted (GRUB: a VBE mode on a BIOS PC, its framebuffer
    ; in the information, flags bit 12: fbcon.c draws the console there;
    ; its menu's gfxpayload=text keeps VGA's text, as before). QEMU's own
    ; loader (-kernel) does not set one: VGA's text (mynos-gx3x.11)
    MULTIBOOT_VIDEO_MODE   equ 1<<2
    MULTIBOOT_HEADER_FLAGS equ MULTIBOOT_PAGE_ALIGN | MULTIBOOT_MEMORY_INFO | MULTIBOOT_VIDEO_MODE
    CHECKSUM equ -(MULTIBOOT_HEADER_MAGIC + MULTIBOOT_HEADER_FLAGS)

    ; The Multiboot header (ELF Format)
    align 4
    dd MULTIBOOT_HEADER_MAGIC 
    dd MULTIBOOT_HEADER_FLAGS
    dd CHECKSUM
    dd 0, 0, 0, 0, 0            ; (the addresses: the ELF's, flags bit 16 not set)
    dd 0                        ; a linear framebuffer
    dd 1024, 600, 32            ; its size and depth preferred (small netbooks' panels; the stick's menu asks for its own)


_start:
	jmp   multiboot_entry


multiboot_entry:

	;; the BSS zeroed first: the C code expects its uninitialized
	;; variables at 0. A cold start's memory is, but after a reset
	;; (shutdown -r) it holds the previous run's values: the kernel heap's
	;; free lists, the physical memory bitmap... and the third boot found
	;; the heap corrupted. ebx (the multiboot information) is kept.
	cld
	mov	edi, __bss_start
	mov	ecx, _end
	sub	ecx, edi
	xor	eax, eax
	rep stosb

	;; the bootloader leaves esp undefined (multiboot spec): use our own
	;; small boot stack before the first push
	mov	esp, boot_stack_top

	;; save multiboot information pointer on stack
	push ebx

;;; Amount of RAM, in MB. The multiboot information has it (flags bit 0:
;;; mem_upper, in KB above 1MB). Without it, probe the last DWORD of each MB
;;; with a read-back test that restores the original value: the bootloader
;;; may have loaded modules there (the old probe wrote 0x12345678 into
;;; them, corrupting any module that crossed a MB boundary).
	test	DWORD [ebx], 1
	jz	.probe
	mov	eax, [ebx + 8]	; mem_upper (KB)
	shr	eax, 10		; MB above the first one
	add	eax, 1
	jmp	.memdone
.probe:
	mov	ebx, 0x1FFFFC	; last DWORD of the second MB
	xor	eax, eax	; the counter
.count:	
	mov	edx, [ebx]	; save the original value
	mov	ecx, 0x12345678	; test number
	mov	[ebx], ecx	; write the test number in memory
	mov	ecx, [ebx]	; read the test number from memory
	mov	[ebx], edx	; restore the original value
	add	ebx, ONE_M
	add	eax, 1
	cmp	ecx, 0x12345678	; test if the test number was really there
	jz	.count
	mov	ebx, [esp]	; restore the multiboot pointer
.memdone:
	mov	[_asm_global_mem_size], eax 

;;; ENABLE PAGING
;  We put the page directory at 0x100000 (1MB). 

	;; let's clear the first page table and some page tables
	mov	edi, KERNEL_PAGE_DIR
	call	clear_page_table
	mov	edi, KERNEL_FIRST_PAGE_TABLE
	call	clear_page_table
	mov	edi, KERNEL_LAST_BUT_ONE_PAGE_TABLE
	call	clear_page_table
	mov	edi, KERNEL_LAST_PAGE_TABLE
	call	clear_page_table

	;; let's bind the page directory with the page tables
	NEW_ENTRY_IN_PAGE_DIR 0, KERNEL_FIRST_PAGE_TABLE
  	NEW_ENTRY_IN_PAGE_DIR (KLAST_PAGE_DIR_INDEX-1), KERNEL_LAST_BUT_ONE_PAGE_TABLE
	NEW_ENTRY_IN_PAGE_DIR KLAST_PAGE_DIR_INDEX, KERNEL_LAST_PAGE_TABLE

	;; we want to have the page directory and the page tables to be
	;; mapped in our linear space:
	;; - the last linear page table is reserved to map all page tables
	;; - the last entry in the last but one page table map the page dir
	;; - the last but one entry in the last but one page table is where
	;;   we put the stack
	
	;; we now map the page directory...
	mov	eax, PTABLE_ENTRY(KERNEL_LAST_BUT_ONE_PAGE_TABLE, 1023)
	mov	ebx, KERNEL_PAGE_DIR
	or	ebx, FLAG_PAGE_PRESENT
	mov	[eax], ebx

	;; ...now the the first page table...
	mov	eax, PTABLE_ENTRY(KERNEL_LAST_PAGE_TABLE, 0)
	mov	ebx, KERNEL_FIRST_PAGE_TABLE
	or	ebx, FLAG_PAGE_PRESENT
	mov	[eax], ebx
	
	;; ...then the last but one page table...
	mov	eax, PTABLE_ENTRY(KERNEL_LAST_PAGE_TABLE, (KLAST_PAGE_DIR_INDEX - 1))
	mov	ebx, KERNEL_LAST_BUT_ONE_PAGE_TABLE
	or	ebx, FLAG_PAGE_PRESENT
	mov	[eax], ebx
	
	;; ...and finally the last page table
	mov	eax, PTABLE_ENTRY(KERNEL_LAST_PAGE_TABLE, KLAST_PAGE_DIR_INDEX)
	mov	ebx, KERNEL_LAST_PAGE_TABLE
	or	ebx, FLAG_PAGE_PRESENT
	mov	[eax], ebx
	
	;; set the first 1024 entry of the first page table
	;; to map the first 4MB of physical ram
	mov	ecx, 1024	; ELF
	mov	eax, 0x3	; present, writable
	mov	edi, KERNEL_FIRST_PAGE_TABLE
.load_pt:	
	mov	[edi], eax
	add	eax, FOUR_K
	add	edi, 4
	loop	.load_pt

	;; let the stack point to KERNEL_STACK_PAGE
	mov	eax, PTABLE_ENTRY(KERNEL_LAST_BUT_ONE_PAGE_TABLE, 1022)
	mov	ebx, KERNEL_STACK_PAGE
	or	ebx, FLAG_PAGE_PRESENT
	mov	[eax], ebx

	mov	eax, KLAST_PAGE_DIR_INDEX
	mov	ebx, 0x400000	; 4MB
	mul	ebx
	sub	eax, FOUR_K
	dec	eax

	;; restore multiboot information pointer in ebx
	;; EBX MUST NOT CHANGE BEFORE THE CALL TO mynos_main!!!!!!!!
	pop ebx

	;; linear address of stack is the page before the page dir linear page
  	mov	esp, eax
  	mov	ebp, esp
	
	;; move the page dir physical address in cr3
	mov	ecx, KERNEL_PAGE_DIR
	mov	cr3, ecx

	;; enable PG in cr0
  	mov	eax, cr0
  	or	eax, 0x80000000
  	mov	cr0, eax
;;; END OF PAGING CODE

	;; save multiboot information pointer for main
	push ebx
		
;;; jump to main!!!
	call	mynos_main





;;; set all entries to not present. edi must have the page address
clear_page_table:
	;; every entry whole (until 2026 only each entry's last byte was
	;; cleared: QEMU's -kernel gives zeroed memory, GRUB does not, and its
	;; leftovers became present page tables)
	mov	ecx, 1024
.loop:	
	mov	DWORD [edi], 0
	add	edi, 4		; next entry
	loop	.loop
	ret


;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;             GLOBAL SYMBOLS                  ;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

;;; amount of ram
global				_asm_global_mem_size
_asm_global_mem_size:			dd	0

	;; boot stack, used until paging is enabled
	align	16
boot_stack:	times 1024 db 0
boot_stack_top:

global				_asm_last_kernel_page_dir_entry_used
_asm_last_kernel_page_dir_entry_used:	dd	KLAST_PAGE_DIR_ENTRY_USED

global				_asm_first_free_physical_page_address
_asm_first_free_physical_page_address:	dd	KERNEL_FIRST_FREE_PHY_PAGE


global softReset
softReset:
	;; clear interrupt
	cli
	
	;; disable PG in cr0
  	mov	eax, cr0
  	and	eax, 0x7FFFFFFF
  	mov	cr0, eax

	;; set a valid stack
	mov	eax, 0x3FF000
  	mov	esp, eax
  	mov	ebp, esp

	;; restore the original multiboot data
	;; WARNING!!! THIS MAY BE CLEAR!!!
	; mov	ebx, [boot_info_global]

	;; jump to top of the kernel!
	jmp	_start
		
