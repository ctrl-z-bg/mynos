# Step 1's tour: from the boot loader's jump to the first character
echo \n== 1. The boot loader has jumped to _start: eax holds multiboot's\n
echo ==    magic number (0x2badb002), ebx the address of its information\n
break multiboot_entry
continue
printf "eax = 0x%x, ebx = 0x%x\n", $eax, $ebx
echo == its first word, the flags: which fields it filled in (bit 0: memory\n
echo ==    sizes, bit 2: a command line, bit 3: modules)\n
x/wx $ebx
echo == memory below 1 MB and above it, in KB (fields 1 and 2)\n
x/2dw $ebx+4

echo \n== 2. In mynos_main: the stack is boot_stack, at the end of the BSS\n
break mynos_main
continue
printf "esp = 0x%x, boot_stack_top = 0x%x\n", $esp, &boot_stack_top
printf "paging: %s (CR0 bit 31)\n", ($cr0 & 0x80000000) ? "on" : "off"

echo \n== 3. After printk: the text screen at 0xb8000, a character and its\n
echo ==    colour for each place (0x0a: light green on black)\n
break video_font_init
continue
finish
next
x/12xh 0xb8000
printf "%c%c%c%c%c%c%c\n", *(char*)0xb8000, *(char*)0xb8002, *(char*)0xb8004, *(char*)0xb8006, *(char*)0xb8008, *(char*)0xb800a, *(char*)0xb800c
