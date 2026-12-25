/* A plugin's window for claphost and lv2host (xwin.c) */
#include <stddef.h>
int xwin_open(const char * title, int w, int h, char * why, size_t size);   /* 0: why says why not */
unsigned long xwin_id(void);
void xwin_resize(int w, int h);
int xwin_poll(void);                   /* 1: closed by the user */
void xwin_close(void);
