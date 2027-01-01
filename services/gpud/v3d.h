/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * v3d.h: gpud's V3D backend, a Raspberry Pi 4's (V3D 4.2) or 5's (7.1)
 * (mynos-rawl.7; doc/decisions/gpu.md, "The Pis' V3D"): what gpud.c calls.
 * AArch64 only: elsewhere v3_probe finds nothing.
 */
#ifndef V3D_H
#define V3D_H

/* a Pi 4 or 5, by its firmware's device tree and board; nothing of the V3D
   touched (it may be without power): 0, or -1 */
int v3_probe(void);
/* render/1 served; the V3D tested (a ladder, logged) at the first program's
   use, and by "gpud again". /etc/drivers/gpuv3d: "off" */
void v3_up(void);
/* the V3D as it was found */
void v3_down(void);
void v3_name(char * out, int n);
void v3_status(char * out, int n);
int v3_state(char * out, int n);          /* USAGE_* (usage.h), and why in words */

#endif
