# Toolchain for MyNOS user-space programs (static Linux i386 binaries loaded
# by the kernel at 0x40000000). Included by the user-space Makefiles.
#
# musl (the build container, tools/containers/dev, sets the same in the
# environment). -Ttext-segment moves the whole image: musl's crti has an
# .init section that -Ttext would leave at the default address.
MYNOS_CC      ?= musl-gcc
MYNOS_LDFLAGS ?= -static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code \
                 -Wl,--build-id=none

# stdio over libmynos (mynos-lib/src/stdio.c): musl's internal I/O
# functions, taken from libmynos instead of the C library; and Linux's
# calls MyNOS answers as library functions (mynos-lib/src/linux.c: man 3,
# not the kernel's), the whole object by its __mynos_linux_calls
MYNOS_LDFLAGS += -Wl,-u,__stdio_read -Wl,-u,__stdio_write \
                 -Wl,-u,__stdout_write -Wl,-u,__stdio_seek -Wl,-u,__stdio_close \
                 -Wl,-u,__mynos_linux_calls

# memcpy and memmove from libmynos on x86 (mynos-lib/src/memcpy.c: SSE2,
# AVX2), instead of the C library's
MYNOS_LDFLAGS += -Wl,-u,memcpy -Wl,-u,memmove

# what a program does not reach is left out: libmynos is compiled with a
# section for each function (fileio.c came whole into every program,
# mynos-otuj.1)
MYNOS_LDFLAGS += -Wl,--gc-sections
