; The text console's font on a PC's framebuffer (fbcon.c, mynos-gx3x.1):
; Terminus 8x16 (third_party/fonts, SIL Open Font License 1.1), its PSF
; file as it is, in the kernel's image, as on a Raspberry Pi (font.S)
section .rodata
global font_psf, font_psf_end
align 4
font_psf:
	incbin "terminus16.psf"
font_psf_end:
