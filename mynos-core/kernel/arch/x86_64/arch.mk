# x86-64's flags and link (included by mynos-core/CommonHeader;
# doc/decisions/x86-64.md): built in the dev-x86_64 container
CFLAGS += -m64 -mno-red-zone -mcmodel=kernel -ffreestanding
ASFLAGS = -f elf64
# the kernel at 2 MB of physical memory, linked in its gigabyte at the top
# (0xFFFFFFFF80000000 + 2 MB: doc/decisions/higher-half.md); QEMU's -kernel
# takes only 32-bit ELF files: the 64-bit image is copied into one, with
# the sections' physical addresses
ARCH_LINK = $(LD) -m elf_x86_64 -nostdlib $(START) $(OFILESC) $(ALL_OBJ) \
		-T arch/x86_64/kernel.ld -o kernel64.elf && \
	objcopy -O elf32-i386 --change-section-vma '*-0xFFFFFFFF80000000' \
		--change-start -0xFFFFFFFF80000000 kernel64.elf kernel.elf
