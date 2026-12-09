/* test_stun.c: rtcd's STUN (services/rtc/stun.c) on the host, against
   RFC 5769's test vectors; messages built and read back */
#include <stdio.h>
#include <string.h>
#include "../../services/rtc/stun.h"

static int fails;
static void check(const char * what, int ok) { printf("%-60s %s\n", what, ok ? "ok" : "FAIL"); if (!ok) fails++; }
static int hex(const char * h, uint8_t * out) { int n = 0; while (h[0] && h[1]) { if (h[0] == ' ') { h++; continue; } sscanf(h, "%2hhx", &out[n++]); h += 2; } return n; }

int main(void)
{
  uint8_t req[200], resp[200];
  struct stun_in s;
  const char * pw = "VOkJxbRl1RmTxUk/WvJxBt";
  int n, l, port;
  uint32_t v, ip;
  /* RFC 5769 2.1: a request (short-term credentials) */
  n = hex("000100582112a442b7e7a701bc34d686fa87dfae"
          "802200105354554e20746573742063" "6c69656e74"     /* (SOFTWARE "STUN test client") */
          "002400046e0001ff"
          "80290008932ff9b151263b36"
          "000600096576746a3a68367659202020"
          "000800149aeaa70cbfd8cb56781ef2b5b2d3f249c1b571a2"
          "80280004e57a3bcf", req);
  check("RFC 5769 2.1: the request read", stun_parse(&s, req, n) == 0 && s.type == 0x0001);
  check("... its USERNAME", (stun_attr(&s, STUN_A_USERNAME, &l) != NULL) && l == 9 && memcmp(stun_attr(&s, STUN_A_USERNAME, NULL), "evtj:h6vY", 9) == 0);
  check("... its PRIORITY", stun_attr_u32(&s, STUN_A_PRIORITY, &v) == 0 && v == 0x6e0001ff);
  check("... its MESSAGE-INTEGRITY", stun_check_integrity(&s, pw, (int)strlen(pw)) == 0);
  check("... its FINGERPRINT", stun_check_fingerprint(&s) == 0);
  check("... a wrong password refused", stun_check_integrity(&s, "nope", 4) < 0);
  /* RFC 5769 2.2: an IPv4 response */
  n = hex("0101003c2112a442b7e7a701bc34d686fa87dfae"
          "8022000b7465737420766563746f7220"
          "002000080001a147e112a643"
          "000800142b91f599fd9e90c38c7489f92af9ba53f06be7d7"
          "80280004c07d4c96", resp);
  check("RFC 5769 2.2: the response read", stun_parse(&s, resp, n) == 0 && s.type == 0x0101);
  check("... its XOR-MAPPED-ADDRESS: 192.0.2.1:32853", stun_xor_addr(&s, STUN_A_XOR_MAPPED_ADDRESS, &ip, &port) == 0
        && ip == 0xC0000201u && port == 32853);
  check("... its MESSAGE-INTEGRITY", stun_check_integrity(&s, pw, (int)strlen(pw)) == 0);
  check("... its FINGERPRINT", stun_check_fingerprint(&s) == 0);
  /* a message built: read back, checked; changed: refused */
  {
    struct stun_out m;
    uint8_t tx[12] = { 1,2,3,4,5,6,7,8,9,10,11,12 };
    stun_begin(&m, STUN_BINDING | STUN_REQUEST, tx);
    stun_add(&m, STUN_A_USERNAME, "abcd:efgh", 9);
    stun_add_u32(&m, STUN_A_PRIORITY, 1853824767u);
    stun_add_u64(&m, STUN_A_ICE_CONTROLLING, 0x1122334455667788ULL);
    stun_add(&m, STUN_A_USE_CANDIDATE, NULL, 0);
    stun_add_xor_addr(&m, STUN_A_XOR_MAPPED_ADDRESS, 0x0A000202u, 54321);
    stun_add_integrity(&m, "secret", 6);
    stun_add_fingerprint(&m);
    check("a request built: read back", stun_parse(&s, m.buf, m.len) == 0 && memcmp(s.txid, tx, 12) == 0
          && stun_attr(&s, STUN_A_USE_CANDIDATE, &l) && l == 0);
    check("... its address", stun_xor_addr(&s, STUN_A_XOR_MAPPED_ADDRESS, &ip, &port) == 0 && ip == 0x0A000202u && port == 54321);
    check("... its integrity and fingerprint", stun_check_integrity(&s, "secret", 6) == 0 && stun_check_fingerprint(&s) == 0);
    m.buf[30] ^= 1;
    stun_parse(&s, m.buf, m.len);
    check("... a byte changed: both refused", stun_check_integrity(&s, "secret", 6) < 0 && stun_check_fingerprint(&s) < 0);
    check("RTP is not STUN", !stun_is((const uint8_t *)"\x80\x6f\x00\x01\x00\x00\x00\x00\x12\x34\x56\x78\x00\x00\x00\x00\x00\x00\x00\x00", 20));
  }
  printf(fails ? "stun: FAIL (%d)\n" : "stun: all checks passed\n", fails);
  return fails != 0;
}
