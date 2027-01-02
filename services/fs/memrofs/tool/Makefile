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

# createDisk runs on the build host, not on MyNOS. (Static: the i386's too in
# the test container, which has the libraries of 64 bits only)
CC = gcc

SRC     =       $(wildcard *.c)
OFILES  =       $(SRC:%.c=%.o)

# (_FILE_OFFSET_BITS: on the i386 stat refuses a large inode's number, and the
# names of one file were as many copies of it: MyNOX's 620 MB for 50)
CFLAGS = -O2 -D_FILE_OFFSET_BITS=64 -I../../../../mynos-lib/include -I..
LDFLAGS = -static

DEPEND = Makefile.depend

all: createDisk

# (Makefile: linked again when how it is linked changes)
createDisk: $(OFILES) Makefile
	$(CC) $(OFILES) -o createDisk $(LDFLAGS)


# (and compiled again when how it is compiled changes: a tree built before
# _FILE_OFFSET_BITS kept the old object, and MyNOX's image on the i386 was
# 614 MB, which did not start)
$(OFILES): Makefile ../memrofs.h

clean:
	rm -f *~ $(OFILES) createDisk RAMDISK.dsk $(DEPEND)

depend:
	$(RM) $(DEPEND)
	$(CC) $(CFLAGS) -M $(SRC) >> $(DEPEND)

ifeq ($(wildcard $(DEPEND)),$(DEPEND))
include $(DEPEND)
endif
