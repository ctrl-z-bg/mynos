/* MyNOS on x86-64: what the boot gave besides Multiboot 1's information
   (boot.c; mynos-gx3x.1) */
#ifndef X86_64_BOOT_H
#define X86_64_BOOT_H

#include "global.h"

/* the firmware's framebuffer (Multiboot2's, under UEFI); addr 0: none */
struct x86_boot_fb {
  paddr_t addr;
  uint32_t pitch, width, height;
  uint8_t bpp, type;            /* type 1: RGB (the positions below) */
  uint8_t red_pos, red_size, green_pos, green_size, blue_pos, blue_size;
};
extern struct x86_boot_fb x86_boot_fb;

/* a copy of ACPI's RSDP (Multiboot2's), or NULL: smp.c searches then */
extern const uint8_t * x86_boot_rsdp;

/* init_memory's ARCH_RESERVE_HOLES */
void x86_64_reserve_holes(void);

/* the text console on the framebuffer, if there is one (fbcon.c) */
void x86_fb_text_init(void);
/* the framebuffer said in the log (fbcon.c) */
void x86_fb_say(void);

#endif
