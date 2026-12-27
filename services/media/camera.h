/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* camera.h: mediad's camera (camera.c; doc/decisions/webrtc.md, choice 13) */
#ifndef CAMERA_H
#define CAMERA_H

#include <stddef.h>
#include "media.h"

/* its thread (mediad's start) */
void camera_start(void);
/* the session (not opened yet) shows the camera's pictures, live: 0, or
   -1 and *err (no camera) */
int camera_attach(struct media * m, int who, const char ** err);     /* (who: the program that shows it) */
/* a ring of rtcd's (mynos_camera.h's layout, its token) that the
   camera's pictures fill while its wanted is 1: 0, or -1 (not one) */
int camera_send_attach(double token, void * mem, size_t size);
/* that ring is rtcd's again */
void camera_send_detach(double token);

#endif
