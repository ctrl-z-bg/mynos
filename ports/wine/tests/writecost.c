/* What a file write costs on MyNOS, seen from Wine (mynos-m3mx.36): 3 MB
   written to a file in pieces of 1 KB (musl's stdio buffer: wineserver's
   registry save), 4 KB and 64 KB, each piece one WriteFile, so one write()
   to MyNOS; the time, the calls, the MB/s of each.
     writecost FILE [MB]          (default 3)
   Built with llvm-mingw: x86_64-w64-mingw32-clang writecost.c -o writecost.exe */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char ** argv)
{
  const char * name = argc > 1 ? argv[1] : "wc.bin";
  int mb = argc > 2 ? atoi(argv[2]) : 3;
  static char buf[65536];
  int sizes[] = { 1024, 4096, 65536 }, i;
  LARGE_INTEGER f, a, b;
  setvbuf(stdout, NULL, _IONBF, 0);
  memset(buf, 'x', sizeof buf);
  QueryPerformanceFrequency(&f);
  for (i = 0; i < 3; i++) {
    HANDLE h = CreateFileA(name, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    long n = (long)mb * 1048576 / sizes[i], k;
    double ms;
    DWORD w;
    if (h == INVALID_HANDLE_VALUE) { printf("writecost: FAIL %s (%lu)\n", name, GetLastError()); return 1; }
    QueryPerformanceCounter(&a);
    for (k = 0; k < n; k++) WriteFile(h, buf, sizes[i], &w, NULL);
    CloseHandle(h);
    QueryPerformanceCounter(&b);
    ms = (double)(b.QuadPart - a.QuadPart) * 1000.0 / (double)f.QuadPart;
    printf("writecost: %d MB in %5d-byte pieces: %ld calls, %.0f ms, %.1f us a call, %.1f MB/s\n",
           mb, sizes[i], n, ms, ms * 1000.0 / n, mb * 1000.0 / ms);
  }
  DeleteFileA(name);
  return 0;
}
