/* rendertest: gpud's render/1 (doc/decisions/gpu.md) asked what a program
   should not: requests out of place, arguments out of bounds, and jobs
   that reach outside the session's own memory. Each must be refused, or
   the job lost, and the session go on. Prints "rendertest: N ok, M FAIL";
   where there is no 3D engine, "rendertest: no render service", 0. */
#include <stdio.h>
#include <string.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

static int port, ok, bad;
static long long out[2];
static int intel;                               /* crocus's jobs (three words: the batch, the context, 1: anew), not V3D's */

static void is(const char * what, int yes) { if (yes) ok++; else { bad++; printf("rendertest: FAIL %s\n", what); } }

/* request k with n integers: its answer's status; its first two integers
   in out (open: only the token) */
static int ask(int ch, int k, int n, const long long * v)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  int i, st;
  wire_writer_init(&w);
  wire_put_cstring(&w, "render/1");
  wire_put_int(&w, k);
  for (i = 0; i < n; i++) wire_put_int(&w, v[i]);
  st = mynos_send(ch, w.buf, w.len, 0);
  wire_writer_free(&w);
  if (st < 0 || mynos_recv(ch, &m, 0, 15000) < 0) return -99;
  wire_reader_init(&r, m->start, m->size);
  st = (int)wire_get_int(&r);
  out[0] = out[1] = 0;
  if (st == 0 && k != 3) { out[0] = k == 5 ? wire_get_bool(&r) : wire_get_int(&r); if (k == 1 || k == 5) out[1] = wire_get_int(&r); }
  if (st == 0 && k == 0) { char name[32]; wire_get_cstring(&r, name, sizeof name); intel = !strcmp(name, "crocus"); }
  mynos_freeMsg(&m);
  return st;
}
#define ASK(ch, k, ...) ask(ch, k, (int)(sizeof((long long[]){__VA_ARGS__}) / sizeof(long long)), (long long[]){__VA_ARGS__})

int main(void)
{
  mynos_msg_t * page, * mem;
  long long token, h, at, f, done0;
  volatile long long * p;
  int ch, i;
  if ((port = mynos_registryLookUp("render")) < 0) { puts("rendertest: no render service"); return 0; }
  ch = mynos_connectToPort(port);
  is("create before open refused", ASK(ch, 1, 4096, 0) != 0);
  ch = mynos_connectToPort(port);
  if (ask(ch, 0, 0, NULL) != 0 || mynos_recv(ch, &page, 0, 5000) < 0) { puts("rendertest: FAIL open"); return 1; }
  token = out[0];
  p = page->start;
  is("nothing done yet", p[0] == 0 && p[1] == 0);
  is("a buffer of 0 bytes refused", ASK(ch, 1, 0, 0) != 0);
  is("a buffer of 1 TB refused", ASK(ch, 1, 1LL << 40, 0) != 0);
  is("a buffer at address 0x1001 refused", ASK(ch, 1, 4096, 0x1001) != 0);
  is("a buffer past the end refused", ASK(ch, 1, 4096, 1LL << 40) != 0);
  is("a buffer at an address chosen", ASK(ch, 1, 8192, 0x4000000) == 0 && out[1] == 0x4000000);
  h = out[0];
  is("another over it refused", ASK(ch, 1, 4096, 0x4001000) != 0);
  is("a buffer anywhere", ASK(ch, 1, 4096, 0) == 0 && out[1] != 0);
  at = out[1];
  is("mapped", ASK(ch, 2, h) == 0 && mynos_recv(ch, &mem, 0, 5000) >= 0 && mem->size == 8192);
  for (i = 0; i < 8192 && !((char *)mem->start)[i]; i++) ;
  is("its memory zero", i == 8192);
  is("a buffer not there refused", ASK(ch, 2, 4000) != 0 && ASK(ch, 3, -1) != 0);
  is("an engine not there refused", ASK(ch, 4, 99, 0, 1, 0) != 0);
  is("a job of 1000 words refused", ASK(ch, 4, 0, 0, 1000, 0) != 0);
  is("a fence to come refused", ASK(ch, 4, 0, 1, 77, 1, 0) != 0);
  /* drawings: their list where the session has nothing; then in a page of
     zeros (a list that ends at once, never done) */
  is("a job outside its memory taken", intel ? ASK(ch, 4, 0, 0, 3, 0x70000000, 0, 1) == 0 : ASK(ch, 4, 0, 0, 8, 0, 0, 0x70000000, 0x70000100, 0, 0, 0, 0) == 0);
  f = out[0];
  is("waited for", ASK(ch, 5, token, f, 2000) == 0 && out[0] == 1);
  is("and lost", out[1] == 1 && p[0] == f && p[1] == 1);
  is("an empty job taken", intel ? ASK(ch, 4, 0, 0, 3, at, 0, 1) == 0 : ASK(ch, 4, 0, 0, 8, 0, 0, at, at + 256, 0, 0, 0, 0) == 0);
  f = out[0];
  for (i = 0; i < 8; i++) if (ASK(ch, 5, token, f, 2000) != 0 || out[0]) break;
  is("and over in the end", out[0] == 1 && p[0] == f);
  if (intel) {
    /* (what the empty job found: no end, stopped after its 2 s and lost) */
    is("and lost too", p[1] == 2);
    is("a context that is not there: a job", ASK(ch, 4, 0, 0, 3, at, 16, 1) == 0);
  } else is("a texture's layout outside its memory", ASK(ch, 4, 1, 0, 12, 0x70000000, 64, 0, 0, 0x71000000, 0, 0x3f003f, 0, 0, 0, 0, 0x04000000) == 0);
  f = out[0];
  for (i = 0; i < 8; i++) if (ASK(ch, 5, token, f, 2000) != 0 || out[0]) break;
  is("over too", out[0] == 1 && p[0] == f);
  done0 = p[1];
  is("another's token refused", ASK(ch, 5, token ^ 1, 1, 0) != 0);
  is("closed", ASK(ch, 3, h) == 0 && ASK(ch, 2, h) != 0);
  is("its address free again", ASK(ch, 1, 4096, 0x4000000) == 0);
  printf("rendertest: %d ok, %d FAIL (%lld jobs lost, as asked)\n", ok, bad, done0);
  return bad != 0;
}
