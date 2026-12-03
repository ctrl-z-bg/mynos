/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program; if not, write to the Free Software
  Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.
*/

#ifndef __IRQ_H__
#define __IRQ_H__

#include "global.h"

/* the init function */
void __OS_initExternalIRQs();

int __OS_driverRegister(char * name, uint32_t irq, 
			uint32_t * io, uint32_t * mem);
int __OS_irq_owns(uint32_t irq, int pid);
int __OS_irq_valid(uint32_t irq);
void __OS_irq_processEnded(int pid);
void __OS_irq_enable(uint32_t irq, int pid);
uint32_t __OS_irq_count(int n);

#endif
