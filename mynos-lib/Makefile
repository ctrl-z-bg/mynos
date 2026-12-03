# MyNOS
# Copyright (C) 2002
# MyNOS team (http://sourceforge.net/projects/mynos/)
#
# This library is free software; you can redistribute it and/or modify
# it under the terms of the GNU Lesser General Public License, version
# 2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
# SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
# A program may contain it and have the license its authors choose.

DIRS = src
AR = ar

.PHONY  : all clean

all:
	make -C src
	$(AR) rc lib/libmynos.a src/*.o

clean:
	make -C src clean
	rm -f *~ *.o lib/libmynos.a include/*~
