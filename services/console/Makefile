# MyNOS
# Copyright (C) 2002
# MyNOS team (http://sourceforge.net/projects/mynos/)
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.

.PHONY  : all clean

include ../../mynos.mk
CC = $(MYNOS_CC)

SRC     =       $(wildcard *.c)
OFILES  =       $(SRC:%.c=%.o)

DEPEND = Makefile.depend

CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: consoled

# (the virtio keyboard's queue is a structure of its: its size may change)
consoled.o: ../../mynos-lib/include/mynos_virtio.h
consoled: $(OFILES) ../../mynos-lib/lib/libmynos.a
	$(CC) $(OFILES) -o consoled $(LDFLAGS)


clean:
	rm -f *~ $(OFILES) consoled $(DEPEND)

depend:
	$(RM) $(DEPEND)
	$(CC) $(CFLAGS) -M $(SRC) >> $(DEPEND)

ifeq ($(wildcard $(DEPEND)),$(DEPEND))
include $(DEPEND)
endif
