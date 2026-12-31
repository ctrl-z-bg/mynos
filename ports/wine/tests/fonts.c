/* What fonts a Windows program finds under Wine (mynos-m3mx.34,
   ports/wine/check-x11.sh): the families GDI enumerates, then for the
   faces programs ask for most (Arial, Times New Roman, Courier New, a
   DejaVu), the family it gets, its full name and kind (the outline
   metrics). Built with llvm-mingw: x86_64-w64-mingw32-clang fonts.c -lgdi32 */
#include <windows.h>
#include <stdio.h>

static int CALLBACK family(const LOGFONTA *lf, const TEXTMETRICA *tm, DWORD type, LPARAM n)
{
  (void)tm;
  printf("family %s%s\n", lf->lfFaceName, (type & TRUETYPE_FONTTYPE) ? " (TrueType)" : "");
  ++*(int *)n;
  return 1;
}

int main(void)
{
  static const char *ask[] = { "Arial", "Times New Roman", "Courier New", "DejaVu Sans", 0 };
  HDC dc = CreateCompatibleDC(NULL);
  LOGFONTA lf = { 0 };
  int n = 0, i;
  char buf[4096];
  lf.lfCharSet = DEFAULT_CHARSET;
  EnumFontFamiliesExA(dc, &lf, (FONTENUMPROCA)family, (LPARAM)&n, 0);
  printf("families %d\n", n);
  for (i = 0; ask[i]; i++) {
    HFONT f = CreateFontA(-16, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, 0, 0, ask[i]);
    HGDIOBJ old = SelectObject(dc, f);
    OUTLINETEXTMETRICA *otm = (OUTLINETEXTMETRICA *)buf;
    if (GetOutlineTextMetricsA(dc, sizeof buf, otm)) {
      /* (a replacement takes the name asked for: its full name and kind
         say which font it is) */
      BYTE pf = otm->otmTextMetrics.tmPitchAndFamily;
      const char *kind = (pf & 0xf0) == FF_ROMAN ? "serif" : (pf & 0xf0) == FF_SWISS ? "sans"
                         : (pf & 0xf0) == FF_MODERN ? "modern" : "other";
      printf("asked %s: got %s, %s, %s, %s\n", ask[i], buf + (UINT_PTR)otm->otmpFamilyName,
             buf + (UINT_PTR)otm->otmpFullName, kind,
             (pf & TMPF_FIXED_PITCH) ? "proportional" : "fixed pitch");
    }
    else printf("asked %s: no outline font\n", ask[i]);
    SelectObject(dc, old);
    DeleteObject(f);
  }
  return 0;
}
