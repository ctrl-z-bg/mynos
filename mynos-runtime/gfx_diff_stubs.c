/* The columns where two pictures' rows differ (mynos-r3lm): Gui's frames
   (Frame_rects) narrowed to what changed, at memory speed. Called by name
   only (CAP_STUBS: Caps, set up by Display_buffers): a program linked for
   an older runtime does without it, in OCaml. */

#include <string.h>
#include <stdint.h>
#include <caml/mlvalues.h>
#include <caml/bigarray.h>

/* the first index in [i, n) where a and b differ, or n */
static long first_diff(const uint32_t * a, const uint32_t * b, long i, long n)
{
  while (i + 4 <= n) {
    uint64_t x0, x1, y0, y1;
    memcpy(&x0, a + i, 8); memcpy(&y0, b + i, 8);
    memcpy(&x1, a + i + 2, 8); memcpy(&y1, b + i + 2, 8);
    if ((x0 ^ y0) | (x1 ^ y1)) break;
    i += 4;
  }
  while (i < n && a[i] == b[i]) i++;
  return i;
}

/* the end (one past the last index) of the differences in [s, n), or s */
static long last_diff_end(const uint32_t * a, const uint32_t * b, long s, long n)
{
  long i = n;
  while (i - 4 >= s) {
    uint64_t x0, x1, y0, y1;
    memcpy(&x0, a + i - 4, 8); memcpy(&y0, b + i - 4, 8);
    memcpy(&x1, a + i - 2, 8); memcpy(&y1, b + i - 2, 8);
    if ((x0 ^ y0) | (x1 ^ y1)) break;
    i -= 4;
  }
  while (i > s && a[i - 1] == b[i - 1]) i--;
  return i;
}

/* caml_gfx_band_columns pa pb (sa, sb, y, n, width): rows y .. y + n - 1
   of the int32 Bigarrays pa (row stride sa) and pb (sb), compared in
   columns 0 .. width - 1: first * 65536 + end of the columns that differ,
   or -1 when none do. The caller keeps the rows inside both arrays. */
CAMLprim value caml_gfx_band_columns(value pa, value pb, value geom)
{
  const uint32_t * a = Caml_ba_data_val(pa), * b = Caml_ba_data_val(pb);
  long sa = Long_val(Field(geom, 0)), sb = Long_val(Field(geom, 1));
  long y = Long_val(Field(geom, 2)), n = Long_val(Field(geom, 3));
  long w = Long_val(Field(geom, 4));
  long l = w, e = 0, r;
  if (w <= 0 || n <= 0 || y < 0 || w > 65535
      || (y + n - 1) * sa + w > (long) Caml_ba_array_val(pa)->dim[0]
      || (y + n - 1) * sb + w > (long) Caml_ba_array_val(pb)->dim[0])
    return Val_long(-1);
  for (r = y; r < y + n; r++) {
    const uint32_t * ra = a + r * sa, * rb = b + r * sb;
    if (l > 0) l = first_diff(ra, rb, 0, l);
    if (e < w) { long f = last_diff_end(ra, rb, e, w); if (f > e) e = f; }
  }
  return Val_long(l < e ? l * 65536 + e : -1);
}
