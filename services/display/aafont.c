/* displayd's text in an antialiased TrueType face (mynos-uqow,
   doc/decisions/gui.md 7): Liberation Mono's glyphs drawn by stb_truetype
   once, at start, for the characters titles and the bar use (Latin, some
   punctuation and arrows), each fitted in Terminus's 8x16 cell so that
   nothing moves; displayd draws Terminus's bitmap for the rest, and for
   all when the faces are missing. Drawn before any thread reads them:
   nothing to lock. As Gfx's text in the programs (Uifont, the same face
   and size). */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#define STB_TRUETYPE_IMPLEMENTATION
#define STBTT_STATIC
#include "stb_truetype.h"
#include "aafont.h"

#define SIZE 13                         /* pixels to the em (Liberation Mono: 0.6 em a cell, 7.8 pixels) */

typedef struct { unsigned char * grey; int w, h, left, top; } glyph_t;

/* the characters drawn at start: U+0020-U+024F, then these */
static const unsigned int extra[] = { 0x2013, 0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2026, 0x2190,
                                      0x2191, 0x2192, 0x2193, 0x2212, 0x00B7, 0x25B2, 0x25BC, 0x2713, 0x2715 };
#define FIRST 0x20
#define LAST 0x24F
#define NEXTRA (sizeof extra / sizeof extra[0])
static glyph_t * table[2];              /* [LAST - FIRST + 1 + NEXTRA], NULL: not loaded */

static unsigned char * read_all(const char * path)
{
  int fd = open(path, O_RDONLY);
  struct stat st;
  unsigned char * b;
  if (fd < 0) return NULL;
  if (fstat(fd, &st) < 0 || st.st_size <= 0 || !(b = malloc(st.st_size))) { close(fd); return NULL; }
  long got = 0;
  while (got < st.st_size) { long n = read(fd, b + got, st.st_size - got); if (n <= 0) break; got += n; }
  close(fd);
  if (got != st.st_size) { free(b); return NULL; }
  return b;
}

static void draw_one(stbtt_fontinfo * f, float scale, unsigned int u, glyph_t * g)
{
  int gi = stbtt_FindGlyphIndex(f, (int)u), x0, y0, x1, y1;
  memset(g, 0, sizeof *g);
  if (gi == 0) { g->w = -1; return; }   /* (none: Terminus's) */
  stbtt_GetGlyphBitmapBox(f, gi, scale, scale, &x0, &y0, &x1, &y1);
  g->w = x1 - x0; g->h = y1 - y0; g->left = x0; g->top = -y0;
  if (g->w <= 0 || g->h <= 0) { g->w = 0; g->h = 0; return; }   /* (a space) */
  g->grey = malloc(g->w * g->h);
  if (!g->grey) { g->w = -1; return; }
  stbtt_MakeGlyphBitmap(f, g->grey, g->w, g->h, g->w, scale, scale, gi);
}

static int load_one(int which, const char * path)
{
  unsigned char * data = read_all(path);
  stbtt_fontinfo f;
  if (!data) return 0;
  if (!stbtt_InitFont(&f, data, stbtt_GetFontOffsetForIndex(data, 0))) { free(data); return 0; }
  float scale = stbtt_ScaleForMappingEmToPixels(&f, SIZE);
  glyph_t * t = calloc(LAST - FIRST + 1 + NEXTRA, sizeof *t);
  if (!t) { free(data); return 0; }
  for (unsigned int u = FIRST; u <= LAST; u++) draw_one(&f, scale, u, &t[u - FIRST]);
  for (unsigned int k = 0; k < NEXTRA; k++) draw_one(&f, scale, extra[k], &t[LAST - FIRST + 1 + k]);
  free(data);
  table[which] = t;
  return 1;
}

int aa_load(const char * regular, const char * bold)
{
  if (!load_one(0, regular)) return 0;
  load_one(1, bold);
  return 1;
}

/* a character's coverage (0 none, 255 full: w x h, its top left at
   (left, -top) from the baseline's origin); NULL: none here (Terminus's) or
   an empty one (w 0) */
const unsigned char * aa_glyph(unsigned int u, int bold, int * w, int * h, int * left, int * top)
{
  glyph_t * t = table[bold && table[1] ? 1 : 0], * g = NULL;
  if (!t) { *w = -1; return NULL; }
  if (u >= FIRST && u <= LAST) g = &t[u - FIRST];
  else for (unsigned int k = 0; k < NEXTRA; k++) if (extra[k] == u) { g = &t[LAST - FIRST + 1 + k]; break; }
  if (!g) { *w = -1; return NULL; }
  *w = g->w; *h = g->h; *left = g->left; *top = g->top;
  return g->grey;
}
