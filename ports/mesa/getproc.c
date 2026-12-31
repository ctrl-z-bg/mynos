/* the real library's side of VirtualGL: GL functions by name, from Mesa's
   EGL (the next one after this library: VirtualGL, before it, has an
   eglGetProcAddress of its own) */
#include <dlfcn.h>
void * glXGetProcAddress(const unsigned char * n)
{
  static void * (*real)(const char *);
  if (!real) real = (void * (*)(const char *))dlsym(RTLD_NEXT, "eglGetProcAddress");
  return real ? real((const char *)n) : 0;
}
