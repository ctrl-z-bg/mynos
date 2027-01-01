/*
 * A 32-bit Windows program under Wine's WoW64 on MyNOS (mynos-m3mx.31):
 * its thread block through %fs (NtCurrentTeb), each thread's its own; an
 * exception raised and caught (SEH: a fault in 32-bit code through the
 * kernel and back, through a vectored handler); a division by zero
 * caught, resumed past the instruction. Built with
 * llvm-mingw's i686 compiler:
 *   i686-w64-mingw32-clang -O2 -o hello32.exe hello32.c
 * Lines "hello32: ... ok" or "FAIL", then "hello32: all checks passed".
 *
 * MyNOS team, 2026. GPL 2 or later.
 */
#include <windows.h>
#include <stdio.h>

static int failed;
static void check(const char *what, int ok)
{
    printf("hello32: %-50s %s\n", what, ok ? "ok" : "FAIL");
    if (!ok) failed++;
}

/* the 32-bit TEB's own fields, read through %fs: its address (Tib.Self),
   the process's and the thread's ids (ClientId) */
static DWORD fs_dword(unsigned off)
{
    DWORD v;
    __asm__ volatile ("movl %%fs:(%1), %0" : "=r"(v) : "r"(off));
    return v;
}
#define FS_SELF 0x18
#define FS_PID  0x20
#define FS_TID  0x24

static volatile LONG good, threads_done;
static DWORD WINAPI worker(void *arg)
{
    int i, ok = 1;
    DWORD self = fs_dword(FS_SELF), tid = GetCurrentThreadId();
    for (i = 0; i < 200000; i++) {
        if (fs_dword(FS_SELF) != self || fs_dword(FS_TID) != tid) ok = 0;
        if (i % 1000 == 0) Sleep(0);
    }
    if (ok) InterlockedIncrement(&good);
    InterlockedIncrement(&threads_done);
    return 0;
}

static volatile DWORD seen;
static LONG CALLBACK handler(EXCEPTION_POINTERS *e)
{
    DWORD c = e->ExceptionRecord->ExceptionCode;
    if (c == 0xE0000001) { seen = c; return EXCEPTION_CONTINUE_EXECUTION; }
    if (c == EXCEPTION_INT_DIVIDE_BY_ZERO) {
        seen = c;
        e->ContextRecord->Eip += 2;                 /* past "div %ecx" (f7 f1) */
        e->ContextRecord->Eax = 77;
        return EXCEPTION_CONTINUE_EXECUTION;
    }
    return EXCEPTION_CONTINUE_SEARCH;
}

int main(void)
{
    HANDLE t[8];
    int i;
    unsigned int r;

    setvbuf(stdout, NULL, _IONBF, 0);
    check("a 32-bit program (pointers of 4 bytes)", sizeof(void *) == 4);
    check("its TEB through %fs, its own", fs_dword(FS_SELF) == (DWORD)(ULONG_PTR)NtCurrentTeb());
    check("the process and thread ids through it", fs_dword(FS_PID) == GetCurrentProcessId() &&
          fs_dword(FS_TID) == GetCurrentThreadId());

    for (i = 0; i < 8; i++) t[i] = CreateThread(NULL, 0, worker, NULL, 0, NULL);
    WaitForMultipleObjects(8, t, TRUE, 60000);
    check("8 threads, each its own TEB through %fs", good == 8 && threads_done == 8);

    AddVectoredExceptionHandler(1, handler);
    RaiseException(0xE0000001, 0, 0, NULL);
    check("an exception raised, handled, continued", seen == 0xE0000001);

    seen = 0;
    __asm__ volatile ("xorl %%edx, %%edx\n\t"
                      "movl $1, %%eax\n\t"
                      "xorl %%ecx, %%ecx\n\t"
                      ".byte 0xf7, 0xf1\n\t"         /* div %ecx */
                      : "=a"(r) : : "ecx", "edx");
    check("a division by zero caught, resumed past it", seen == EXCEPTION_INT_DIVIDE_BY_ZERO && r == 77);

    printf(failed ? "hello32: %d checks FAILED\n" : "hello32: all checks passed\n", failed);
    return failed;
}
