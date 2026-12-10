/* test_dtls.c: rtcd's DTLS-SRTP (services/rtc/dtls.c) on the host: a
   client and a server in one process, each's datagrams the other's; the
   SRTP keys agreed (each's send the other's receive), SRTP between them;
   a fingerprint not the peer's: refused */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include "../../services/rtc/dtls.h"
#include "../../services/rtc/srtp.h"

static int fails;
static void check(const char * what, int ok) { printf("%-60s %s\n", what, ok ? "ok" : "FAIL"); if (!ok) fails++; }

/* each side's datagrams, waiting for the other */
struct pipe { uint8_t d[64][1500]; int n[64], count; };
static struct pipe to_server, to_client;
static void send_to(void * arg, const uint8_t * data, int len)
{
  struct pipe * p = arg;
  if (p->count < 64 && len <= 1500) { memcpy(p->d[p->count], data, len); p->n[p->count++] = len; }
}
static int deliver(struct pipe * p, struct dtls * d)
{
  int i, r = DTLS_AGAIN;
  struct pipe copy = *p;
  p->count = 0;
  for (i = 0; i < copy.count; i++) r = dtls_handle(d, copy.d[i], copy.n[i]);
  return r;
}

static int handshake(struct dtls * c, struct dtls * s, int * rc, int * rs)
{
  int turns;
  to_server.count = to_client.count = 0;
  *rc = dtls_handle(c, NULL, 0);                   /* the ClientHello */
  *rs = DTLS_AGAIN;
  for (turns = 0; turns < 20 && !(*rc != DTLS_AGAIN && *rs != DTLS_AGAIN); turns++) {
    if (to_server.count) *rs = deliver(&to_server, s);
    if (to_client.count) *rc = deliver(&to_client, c);
    if (!to_server.count && !to_client.count) break;
  }
  return turns;
}

int main(void)
{
  struct dtls_cert * cc = dtls_cert_new(), * sc = dtls_cert_new();
  struct dtls * c, * s;
  int rc, rs;
  uint8_t ck[SRTP_MAX_KEY], cs[SRTP_MAX_SALT], crk[SRTP_MAX_KEY], crs[SRTP_MAX_SALT];
  uint8_t sk[SRTP_MAX_KEY], ss[SRTP_MAX_SALT], srk[SRTP_MAX_KEY], srs[SRTP_MAX_SALT];
  check("two certificates made", cc && sc);
  printf("  client %s\n", dtls_cert_fingerprint(cc));
  check("... their fingerprints SDP's form, and not the same",
        strncmp(dtls_cert_fingerprint(cc), "sha-256 ", 8) == 0 && strlen(dtls_cert_fingerprint(cc)) == 8 + 95
        && strcmp(dtls_cert_fingerprint(cc), dtls_cert_fingerprint(sc)) != 0);
  c = dtls_new(cc, 0, send_to, &to_server);
  s = dtls_new(sc, 1, send_to, &to_client);
  dtls_expect(c, dtls_cert_fingerprint(sc));
  dtls_expect(s, dtls_cert_fingerprint(cc));
  handshake(c, s, &rc, &rs);
  check("the handshake: both done", rc == DTLS_DONE && rs == DTLS_DONE);
  if (rc != DTLS_DONE || rs != DTLS_DONE) printf("  client: %s; server: %s\n", dtls_error(c), dtls_error(s));
  check("the profile agreed: AES-256-GCM, the first offered", dtls_srtp_profile(c) == SRTP_AEAD_AES_256_GCM && dtls_srtp_profile(s) == SRTP_AEAD_AES_256_GCM);
  check("SRTP keys exported", dtls_srtp_keys(c, ck, cs, crk, crs) == 0 && dtls_srtp_keys(s, sk, ss, srk, srs) == 0);
  check("... the client's send the server's receive, and back", memcmp(ck, srk, 32) == 0 && memcmp(cs, srs, 12) == 0
        && memcmp(sk, crk, 32) == 0 && memcmp(ss, crs, 12) == 0 && memcmp(ck, sk, 32) != 0);
  {
    struct srtp_ctx tx, rx;
    uint8_t p[200], q[200];
    int n;
    memset(p, 0, sizeof p); p[0] = 0x80; p[1] = 111; p[3] = 1; p[8] = 0xAB; memset(p + 12, 0x42, 100);
    memcpy(q, p, 112);
    srtp_init_profile(&tx, dtls_srtp_profile(c), ck, cs); srtp_init_profile(&rx, dtls_srtp_profile(s), srk, srs);
    n = srtp_protect(&tx, p, 112);
    check("SRTP with those keys, client to server", srtp_unprotect(&rx, p, n) == 112 && memcmp(p, q, 112) == 0);
    srtp_free(&tx); srtp_free(&rx);
  }
  dtls_free(c); dtls_free(s);
  /* a server that expects another certificate */
  {
    struct dtls_cert * other = dtls_cert_new();
    c = dtls_new(cc, 0, send_to, &to_server);
    s = dtls_new(sc, 1, send_to, &to_client);
    dtls_expect(c, dtls_cert_fingerprint(sc));
    dtls_expect(s, dtls_cert_fingerprint(other));
    handshake(c, s, &rc, &rs);
    check("a certificate not the SDP's: refused", rs == DTLS_FAILED);
    printf("  (%s)\n", dtls_error(s));
    dtls_free(c); dtls_free(s); dtls_cert_free(other);
  }
  dtls_cert_free(cc); dtls_cert_free(sc);
  printf(fails ? "dtls: FAIL (%d)\n" : "dtls: all checks passed\n", fails);
  return fails != 0;
}
