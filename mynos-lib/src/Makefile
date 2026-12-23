# MyNOS
# Copyright (C) 2002
# MyNOS team (http://sourceforge.net/projects/mynos/)
#
# This library is free software; you can redistribute it and/or modify
# it under the terms of the GNU Lesser General Public License, version
# 2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
# SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
# A program may contain it and have the license its authors choose.


include ../../mynos.mk
CC = $(MYNOS_CC)
# (a section for each function and variable: a program's link, --gc-sections
# in mynos.mk, keeps only those it reaches, mynos-otuj.1)
CFLAGS = -DMYNOS -Wall -O2 -I../include -ffunction-sections -fdata-sections
LD = ld
MAKE	= make

.PHONY: all clean

SRC	= 	$(wildcard *.c)
OFILES	=	$(SRC:%.c=%.o)

all: $(OFILES)

# (a limit or a request changed in a header: every object made again)
$(OFILES): $(wildcard ../include/*.h) $(wildcard *.h)

clean:
	rm -f *.o *~


# memcpy and memmove (mynos-gyzz.19): optimized, and the compiler must not
# turn their loops into calls to themselves
memcpy.o: CFLAGS += -fno-builtin -fno-tree-loop-distribute-patterns
