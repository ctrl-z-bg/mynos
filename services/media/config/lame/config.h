/* LAME 4.1's configuration for MyNOS: what its configure finds for a
   static library without its decoder. The vector routines
   (HAVE_SSE2_INTRINSICS...) are the Makefile's, by architecture; LAME
   chooses among them at run time. */
#ifndef LAME_CONFIG_H
#define LAME_CONFIG_H
#define STDC_HEADERS 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_LIMITS_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1
#define HAVE_STRINGS_H 1
#define HAVE_STRNLEN 1
#define HAVE_UNISTD_H 1
#define LAME_LIBRARY_BUILD 1
#define TAKEHIRO_IEEE754_HACK 0
#define USE_FAST_LOG 1
#define PACKAGE "lame"
#define VERSION "4.1"
typedef float ieee754_float32_t;
typedef double ieee754_float64_t;
typedef long double ieee854_float80_t;
#endif
