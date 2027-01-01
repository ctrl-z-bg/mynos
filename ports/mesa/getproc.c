/* the real library's side of VirtualGL: GL functions by name, from Mesa's
   EGL (the next one after this library: VirtualGL, before it, has an
   eglGetProcAddress of its own). A program that had libEGL before libGL
   (Wine: win32u takes it at its start, libGL later by dlopen) has none
   after this one: then libEGL's own, by its handle (mynos-rawl.17). */
#include <dlfcn.h>
void * glXGetProcAddress(const unsigned char * n)
{
  static void * (*real)(const char *);
  if (!real) real = (void * (*)(const char *))dlsym(RTLD_NEXT, "eglGetProcAddress");
  if (!real) {
    void * egl = dlopen("libEGL.so.1", RTLD_LAZY);
    if (egl) real = (void * (*)(const char *))dlsym(egl, "eglGetProcAddress");
  }
  return real ? real((const char *)n) : 0;
}
