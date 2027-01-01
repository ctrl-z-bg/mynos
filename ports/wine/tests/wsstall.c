/* wineserver's answers timed (mynos-m3mx.36): a trivial request to it
   (SetEvent) again and again for SECONDS, every answer later than LIMIT ms
   printed with its time since the program began; the registry changed
   every MOD ms meanwhile (0: never), as a program's settings would be,
   which is what wineserver's periodic save (each 30 s) then writes.
     wsstall SECONDS [LIMIT [MOD]]      (defaults 75, 30, 500)
   Lines: "late T ms: N ms" and at the end "calls C, worst W ms, late L".
   Built with llvm-mingw: x86_64-w64-mingw32-clang wsstall.c -o wsstall.exe -ladvapi32 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char ** argv)
{
  int seconds = argc > 1 ? atoi(argv[1]) : 75, limit = argc > 2 ? atoi(argv[2]) : 30;
  int mod = argc > 3 ? atoi(argv[3]) : 500;
  LARGE_INTEGER f, t0, a, b;
  HANDLE e = CreateEventA(NULL, FALSE, FALSE, NULL);
  HKEY k = NULL;
  double worst = 0, last_mod = -1e9;
  long calls = 0, late = 0, n = 0;
  setvbuf(stdout, NULL, _IONBF, 0);
  if (mod > 0 && RegCreateKeyExA(HKEY_CURRENT_USER, "Software\\MyNOS\\wsstall", 0, NULL, 0, KEY_SET_VALUE, NULL, &k, NULL))
    k = NULL;
  QueryPerformanceFrequency(&f);
  QueryPerformanceCounter(&t0);
  printf("wsstall: %d s, late over %d ms, the registry changed every %d ms\n", seconds, limit, mod);
  for (;;) {
    double now, ms;
    QueryPerformanceCounter(&a);
    now = (double)(a.QuadPart - t0.QuadPart) * 1000.0 / (double)f.QuadPart;
    if (now > seconds * 1000.0) break;
    if (k && now - last_mod >= mod) {
      n++; RegSetValueExA(k, "n", 0, REG_DWORD, (const BYTE *)&n, sizeof n); last_mod = now;
    }
    SetEvent(e);
    QueryPerformanceCounter(&b);
    ms = (double)(b.QuadPart - a.QuadPart) * 1000.0 / (double)f.QuadPart;
    calls++;
    if (ms > worst) worst = ms;
    if (ms > limit) { late++; printf("late %.0f ms: %.0f ms\n", now, ms); }
    Sleep(2);
  }
  printf("wsstall: calls %ld, worst %.0f ms, late %ld\n", calls, worst, late);
  return 0;
}
