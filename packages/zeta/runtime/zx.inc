; The ZX Spectrum's equates for Zeta's runtime (zx.asm); bios.inc is the
; MSX's.
DBG_DATA equ 0x2F           ; Zeta's debug port (tests): ASCII written here
SCREEN equ 0x4000           ; the bitmap, 6144 bytes in three thirds
ATTRS equ 0x5800            ; the attributes, a cell each (768)
ROMFONT equ 0x3C00          ; the ROM's characters, 8 bytes each from 0 (32 up used)
