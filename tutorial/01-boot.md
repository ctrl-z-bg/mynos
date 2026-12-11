# Step 1: booting and writing on the screen

**What you will see.** QEMU loads the kernel, and the kernel writes

```
Welcome to MyNOS 1.0.1+... (i386)
```

on the screen and on its log port. Then it stops.

**The files.** `start.asm` (without paging: step 2), `main.c` (only the
beginning of `mynos_main`), `video.c`, `io.c`, `kutils.c`.

## The concepts

**Multiboot.** Nobody loads MyNOS from the disk's first sector any more.
A boot loader that follows the *multiboot* specification (GRUB, or QEMU's
`-kernel`) does it. That loader:
- reads the kernel's ELF file;
- puts it where its program headers say (`-Ttext 0x200000`: at 2 MB);
- switches the processor to 32-bit protected mode, with flat segments;
- jumps to the kernel's entry point, with two registers set: `eax` holds
  the magic number `0x2BADB002`, and `ebx` the address of a structure
  describing the machine (the memory's size, the modules, the command
  line).

The loader finds the kernel by a **header** in its first 8 KB: three
words, magic `0x1BADB002`, flags, checksum, whose sum is zero.

**What C needs before it runs:**
- a stack, because the loader leaves `esp` undefined;
- the BSS (the uninitialized variables) at zero.

**The screen in text mode.** The VGA card shows 80×25 characters, read
from memory at `0xB8000`. Each place is two bytes: the character (code
page 437), then its colour (background in the high 4 bits, foreground in
the low 4 bits). Writing there *is* writing on the screen. The cursor,
on the other hand, is moved through the card's I/O ports (`0x3D4`,
`0x3D5`).

**I/O ports.** The x86 has a second address space, 65536 ports, reached
only with the `in` and `out` instructions. `io.c` wraps them for C, with
`asm`.

**The log port.** Every character the kernel prints also goes to the
second serial port, COM2 at `0x2F8`. QEMU can write it to a file
(`-serial null -serial file:LOG`). That is how `check-step.sh` and the
test suite read what the kernel says.

## The code

**`start.asm`.** Read it from the top down to `call mynos_main`; skip the
paging, which is step 2's.

1. The multiboot header: `MULTIBOOT_HEADER_MAGIC`, the flags (pages
   aligned, memory information), `CHECKSUM` as minus their sum.
2. `multiboot_entry`: `rep stosb` zeroes from `__bss_start` to `_end`.
   The linker defines both. Why zero them, when memory at power-on
   already is? Because after a reset it holds the previous run's
   values. The JOURNAL tells the hunt that found it: the third boot
   after `shutdown -r` found the kernel's heap corrupted.
3. `mov esp, boot_stack_top`: a 1 KB stack, reserved at the end of the
   file.
4. `push ebx`: `mynos_main` will get the multiboot structure as its
   argument.
5. The memory's size. If the loader filled it in (flag bit 0), it is
   `mem_upper` in KB. Otherwise the kernel probes it: it writes a test
   number one megabyte further each time, until it no longer reads it
   back.
6. `call mynos_main`. Then `cli; hlt`, in case main returns, as it does
   at this step.

**`io.c`.** `inportb` and `outportb`: one line of `asm` each. The
constraints `"d"(port)` and `"a"(value)` ask gcc to put the port in
`dx` and the value in `al`, as `out` wants.

**`video.c`.** At this step it holds only `printk`'s path, 239 of its
657 lines:
- `printk` calls `print_char` for each character;
- `print_char` (`_print_char` with the kernel's colour) sends the
  character to `log_char`, then `control` handles `\n`, `\r`, `\b` and
  tabs, and `put` writes the others at `CELL(row, col)`;
- `newline` moves to the next line, and scrolls the screen up at the
  bottom (`scroll_up`);
- `show_cursor` and `update_cursor` move the hardware cursor.

`log_char` sets COM2 up the first time:
- no interrupts;
- the divisor's latch (DLAB) on, divisor 1 (115200 baud);
- 8N1.

Then for each character it waits until the transmitter is empty (bit 5
of the line status register, port `0x2FD`).

The rest of `video.c` is for programs, and comes with them in step 7:
a VT100 terminal (the escape sequences, the colours, the alternate
screen), UTF-8 shown with VGA's font, six glyphs redrawn
(`video_font_init`), and the scrollback. The kernel's own log, which
programs read with a native call, comes in step 8.

**`main.c`.** `mynos_main` does only `cli`, `clear_screen()` and
`printk("Welcome ...")` at this step.

## Build, boot, check

```sh
tutorial/build-step.sh 1
tutorial/check-step.sh 1
```

```
Welcome to MyNOS 1.0.1+38-tutorial-2c8426aa (i386)

ok    Welcome to MyNOS
```

The build makes no stubs: these five files need nothing of later steps.
From step 3 on, `tutorial/out/stepN/mynos-core/kernel/stubs.c` holds
them.

## The tour

```sh
tutorial/tour.sh 1
```

It stops three times:
- **At `multiboot_entry`:** `eax` is `0x2badb002` and `ebx` points to
  the multiboot structure. Its flags (`0x24f`) say which fields are
  filled in, and memory is 639 KB below 1 MB and 31616 KB above.
- **In `mynos_main`:** `esp` is just below `boot_stack_top`, and paging
  is off.
- **After the `printk`:** the words at `0xB8000` are `0x0a57 0x0a65
  ...`, that is `W` and `e` in colour `0x0a`, light green on black.

## In the book

*The MyNOS Reference Manual*, appendix A.2, "The boot"
(`doc/manual/appendix-a-microkernel.md`): the whole of `mynos_main`, of
which this step writes the first lines. Appendix J.2 lists the
*Multiboot Specification*, the source for the header and the structure
`ebx` points to.
