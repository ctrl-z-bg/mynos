/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

#ifndef __TIME_H__
#define __TIME_H__

#include "global.h"

/* Linux clock ids */
#define CLOCK_REALTIME  0
#define CLOCK_MONOTONIC 1
#define CLOCK_PROCESS_CPUTIME_ID 2
#define CLOCK_THREAD_CPUTIME_ID  3
#define CLOCK_REALTIME_COARSE 5
#define CLOCK_REALTIME_ALARM  8
#define CLOCK_TAI            11

/* read the CMOS real-time clock (call once at boot) */
void time_init();

/* current time of a clock: the wall clock's (since 1970) for
   CLOCK_REALTIME and the ids that are the same clock on Linux
   (_COARSE, _ALARM, TAI: offset 0 unless a time daemon sets one), the
   CPU-time clocks (the current process's CPU time; a thread's is its
   process's), or any other id (monotonic, since boot) */
void time_now(uint32_t clock, uint32_t * sec, uint32_t * nsec);

/* ticks needed to wait at least sec + nsec */
uint32_t time_toTicks(uint32_t sec, uint32_t nsec);

/* block the current thread */
void time_sleepTicks(uint32_t ticks);
void time_sleepUsec(uint32_t usec);

#endif
