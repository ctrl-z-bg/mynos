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
 * cxxrt.cpp: what C++ code needs of a C++ library, for openh264's
 * decoder (doc/decisions/media.md, choice 9): MyNOS has no C++ library,
 * so openh264 is compiled without one (-nostdinc++ -fno-exceptions
 * -fno-rtti -fno-threadsafe-statics: only C's headers, musl's) and its
 * new and delete are malloc and free. Nothing else: no exceptions, no
 * type information, no static object guarded.
 */

#include <stdlib.h>

void * operator new(size_t n) { return malloc(n ? n : 1); }
void * operator new[](size_t n) { return malloc(n ? n : 1); }
void operator delete(void * p) noexcept { free(p); }
void operator delete[](void * p) noexcept { free(p); }
void operator delete(void * p, size_t) noexcept { free(p); }
void operator delete[](void * p, size_t) noexcept { free(p); }

/* a pure virtual function called: a bug */
extern "C" void __cxa_pure_virtual(void) { abort(); }
