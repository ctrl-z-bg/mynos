/* jsd's Web Cryptography primitives: __crypto(op, ...), the arithmetic
   of Ariadne's crypto.subtle (its API, the algorithms' parameters and the
   keys' formats are the prelude's, by the Web Cryptography spec), from
   mbedTLS (third_party/mbedtls). Bytes in as Uint8Array or ArrayBuffer,
   out as ArrayBuffer; a failure thrown as an Error whose message starts
   with the DOMException's name ("OperationError: ...", "DataError: ..."). */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include <pthread.h>
#include "quickjs.h"
#include "mbedtls/md.h"
#include "mbedtls/pkcs5.h"
#include "mbedtls/hkdf.h"
#include "mbedtls/aes.h"
#include "mbedtls/gcm.h"
#include "mbedtls/nist_kw.h"
#include "mbedtls/ecp.h"
#include "mbedtls/ecdsa.h"
#include "mbedtls/ecdh.h"
#include "mbedtls/rsa.h"
#include "mbedtls/bignum.h"
#include "mbedtls/platform_util.h"

#include "webcrypto.h"

/* the kernel's randomness (getrandom), for keys, nonces and blinding */
static int rng(void * p, unsigned char * b, size_t n) {
  size_t got = 0;
  (void)p;
  while (got < n) {
    ssize_t r = getrandom(b + got, n - got, 0);
    if (r <= 0) return -1;
    got += (size_t)r;
  }
  return 0;
}

static JSValue fail(JSContext * cx, const char * name, const char * what) {
  return JS_ThrowPlainError(cx, "%s: %s", name, what);
}

/* an argument's bytes (a Uint8Array's view, or an ArrayBuffer's); an
   empty one may be NULL with *n 0 */
static int bytes_of(JSContext * cx, JSValueConst v, const uint8_t ** p, size_t * n) {
  uint8_t * b;
  *n = 0;
  b = JS_GetUint8Array(cx, n, v);
  if (b || (!JS_HasException(cx) && *n == 0)) { *p = b; return 0; }
  JS_FreeValue(cx, JS_GetException(cx));
  *n = 0;
  b = JS_GetArrayBuffer(cx, n, v);
  if (b || (!JS_HasException(cx) && *n == 0)) { *p = b; return 0; }
  return -1;
}

static JSValue buf(JSContext * cx, const uint8_t * b, size_t n) { return JS_NewArrayBufferCopy(cx, b, n); }

static const mbedtls_md_info_t * md_of(const char * h) {
  if (!strcmp(h, "SHA-1")) return mbedtls_md_info_from_type(MBEDTLS_MD_SHA1);
  if (!strcmp(h, "SHA-256")) return mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
  if (!strcmp(h, "SHA-384")) return mbedtls_md_info_from_type(MBEDTLS_MD_SHA384);
  if (!strcmp(h, "SHA-512")) return mbedtls_md_info_from_type(MBEDTLS_MD_SHA512);
  return NULL;
}

/* ---- arguments ---- */
typedef struct { JSContext * cx; int argc; JSValueConst * argv; const char * strs[12]; int nstr; } args_t;

static const char * str_arg(args_t * a, int i) {
  const char * s;
  if (i >= a->argc) return NULL;
  s = JS_ToCString(a->cx, a->argv[i]);
  if (s && a->nstr < 12) a->strs[a->nstr++] = s;
  return s;
}
static int bytes_arg(args_t * a, int i, const uint8_t ** p, size_t * n) {
  if (i >= a->argc) { *p = NULL; *n = 0; return -1; }
  return bytes_of(a->cx, a->argv[i], p, n);
}
static int int_arg(args_t * a, int i, int64_t * v) {
  if (i >= a->argc) return -1;
  return JS_ToInt64(a->cx, v, a->argv[i]);
}

/* ---- AES ---- */
/* CTR as Web Cryptography has it: the counter, the block's low [len]
   bits, wraps within them (the rest of the block fixed) */
static void ctr_inc(uint8_t c[16], int len) {
  int i = 15, bits = len;
  while (bits > 0) {
    if (bits >= 8) { if (++c[i] != 0) return; bits -= 8; i--; }
    else {
      uint8_t mask = (uint8_t)((1u << bits) - 1), v = (uint8_t)((c[i] & mask) + 1);
      c[i] = (uint8_t)((c[i] & ~mask) | (v & mask));
      return;
    }
  }
}

static JSValue aes(args_t * a) {
  JSContext * cx = a->cx;
  const char * mode = str_arg(a, 1);
  int64_t enc = 0, param = 0;
  const uint8_t * key, * iv, * data, * aad;
  size_t kn, ivn, n, aadn;
  JSValue r = JS_EXCEPTION;
  if (!mode || int_arg(a, 2, &enc) < 0 || bytes_arg(a, 3, &key, &kn) < 0 || bytes_arg(a, 4, &iv, &ivn) < 0
      || bytes_arg(a, 5, &data, &n) < 0 || int_arg(a, 6, &param) < 0) return JS_EXCEPTION;
  if (bytes_arg(a, 7, &aad, &aadn) < 0) { if (JS_HasException(cx)) return JS_EXCEPTION; aad = NULL; aadn = 0; }
  if (kn != 16 && kn != 24 && kn != 32) return fail(cx, "OperationError", "an AES key is 128, 192 or 256 bits");
  if (!strcmp(mode, "CBC") || !strcmp(mode, "CTR")) {
    mbedtls_aes_context c;
    uint8_t * out;
    size_t on;
    if (ivn != 16) return fail(cx, "OperationError", "the iv or counter is 16 bytes");
    mbedtls_aes_init(&c);
    if (!strcmp(mode, "CTR")) {
      uint8_t ctr[16], ks[16];
      size_t blocks = (n + 15) / 16, i;
      if (param < 1 || param > 128) { mbedtls_aes_free(&c); return fail(cx, "OperationError", "the counter's length is 1 to 128 bits"); }
      if (param < 64 && blocks > ((size_t)1 << param)) { mbedtls_aes_free(&c); return fail(cx, "OperationError", "the counter would repeat"); }
      out = malloc(n ? n : 1);
      if (!out) { mbedtls_aes_free(&c); return JS_ThrowOutOfMemory(cx); }
      mbedtls_aes_setkey_enc(&c, key, (unsigned)(kn * 8));
      memcpy(ctr, iv, 16);
      for (i = 0; i < n; i++) {
        if (i % 16 == 0) { mbedtls_aes_crypt_ecb(&c, MBEDTLS_AES_ENCRYPT, ctr, ks); ctr_inc(ctr, (int)param); }
        out[i] = data[i] ^ ks[i % 16];
      }
      r = buf(cx, out, n);
      free(out); mbedtls_aes_free(&c);
      return r;
    }
    /* CBC, with PKCS #7's padding */
    if (enc) {
      size_t pad = 16 - n % 16;
      uint8_t ivc[16];
      on = n + pad;
      out = malloc(on);
      if (!out) { mbedtls_aes_free(&c); return JS_ThrowOutOfMemory(cx); }
      if (n) memcpy(out, data, n);
      memset(out + n, (int)pad, pad);
      memcpy(ivc, iv, 16);
      mbedtls_aes_setkey_enc(&c, key, (unsigned)(kn * 8));
      mbedtls_aes_crypt_cbc(&c, MBEDTLS_AES_ENCRYPT, on, ivc, out, out);
      r = buf(cx, out, on);
    } else {
      uint8_t ivc[16];
      size_t pad, i;
      if (n == 0 || n % 16) { mbedtls_aes_free(&c); return fail(cx, "OperationError", "the data is not whole blocks"); }
      out = malloc(n);
      if (!out) { mbedtls_aes_free(&c); return JS_ThrowOutOfMemory(cx); }
      memcpy(ivc, iv, 16);
      mbedtls_aes_setkey_dec(&c, key, (unsigned)(kn * 8));
      mbedtls_aes_crypt_cbc(&c, MBEDTLS_AES_DECRYPT, n, ivc, data, out);
      pad = out[n - 1];
      if (pad < 1 || pad > 16) { free(out); mbedtls_aes_free(&c); return fail(cx, "OperationError", "bad padding"); }
      for (i = n - pad; i < n; i++)
        if (out[i] != pad) { free(out); mbedtls_aes_free(&c); return fail(cx, "OperationError", "bad padding"); }
      r = buf(cx, out, n - pad);
    }
    free(out); mbedtls_aes_free(&c);
    return r;
  }
  if (!strcmp(mode, "GCM")) {
    mbedtls_gcm_context g;
    size_t tag = (size_t)param / 8;
    uint8_t * out;
    if (tag < 4 || tag > 16) return fail(cx, "OperationError", "a bad tag length");
    if (ivn == 0) return fail(cx, "OperationError", "an empty iv");
    mbedtls_gcm_init(&g);
    if (mbedtls_gcm_setkey(&g, MBEDTLS_CIPHER_ID_AES, key, (unsigned)(kn * 8))) { mbedtls_gcm_free(&g); return fail(cx, "OperationError", "the key"); }
    if (enc) {
      out = malloc(n + tag);
      if (!out) { mbedtls_gcm_free(&g); return JS_ThrowOutOfMemory(cx); }
      if (mbedtls_gcm_crypt_and_tag(&g, MBEDTLS_GCM_ENCRYPT, n, iv, ivn, aad, aadn, data, out, tag, out + n))
        r = fail(cx, "OperationError", "encryption failed");
      else r = buf(cx, out, n + tag);
    } else {
      if (n < tag) { mbedtls_gcm_free(&g); return fail(cx, "OperationError", "shorter than its tag"); }
      out = malloc(n - tag ? n - tag : 1);
      if (!out) { mbedtls_gcm_free(&g); return JS_ThrowOutOfMemory(cx); }
      if (mbedtls_gcm_auth_decrypt(&g, n - tag, iv, ivn, aad, aadn, data + n - tag, tag, data, out))
        r = fail(cx, "OperationError", "the tag does not match");
      else r = buf(cx, out, n - tag);
    }
    free(out); mbedtls_gcm_free(&g);
    return r;
  }
  if (!strcmp(mode, "KW")) {
    mbedtls_nist_kw_context k;
    size_t on = 0;
    uint8_t * out = malloc(n + 8);
    if (!out) return JS_ThrowOutOfMemory(cx);
    mbedtls_nist_kw_init(&k);
    if (mbedtls_nist_kw_setkey(&k, MBEDTLS_CIPHER_ID_AES, key, (unsigned)(kn * 8), enc ? 1 : 0))
      r = fail(cx, "OperationError", "the key");
    else if (enc ? mbedtls_nist_kw_wrap(&k, MBEDTLS_KW_MODE_KW, data, n, out, &on, n + 8)
                 : mbedtls_nist_kw_unwrap(&k, MBEDTLS_KW_MODE_KW, data, n, out, &on, n + 8))
      r = fail(cx, "OperationError", enc ? "the data is not a multiple of 8 bytes, at least 16" : "unwrapping failed");
    else r = buf(cx, out, on);
    free(out); mbedtls_nist_kw_free(&k);
    return r;
  }
  return fail(cx, "NotSupportedError", "an AES mode");
}

/* ---- elliptic curves (P-256, P-384, P-521; X25519) ---- */
static mbedtls_ecp_group_id curve_of(const char * n) {
  if (!n) return MBEDTLS_ECP_DP_NONE;
  if (!strcmp(n, "P-256")) return MBEDTLS_ECP_DP_SECP256R1;
  if (!strcmp(n, "P-384")) return MBEDTLS_ECP_DP_SECP384R1;
  if (!strcmp(n, "P-521")) return MBEDTLS_ECP_DP_SECP521R1;
  if (!strcmp(n, "X25519")) return MBEDTLS_ECP_DP_CURVE25519;
  return MBEDTLS_ECP_DP_NONE;
}
static int montgomery(const mbedtls_ecp_group * g) { return mbedtls_ecp_get_type(g) == MBEDTLS_ECP_TYPE_MONTGOMERY; }
static size_t field_bytes(const mbedtls_ecp_group * g) { return (g->pbits + 7) / 8; }

/* a private scalar: big-endian (P-*), little-endian and clamped (X25519) */
static int read_d(const mbedtls_ecp_group * g, mbedtls_mpi * d, const uint8_t * b, size_t n) {
  if (montgomery(g)) {
    uint8_t k[32];
    if (n != 32) return -1;
    memcpy(k, b, 32);
    k[0] &= 248; k[31] &= 127; k[31] |= 64;
    return mbedtls_mpi_read_binary_le(d, k, 32);
  }
  if (n != field_bytes(g) && !(g->id == MBEDTLS_ECP_DP_SECP521R1 && n == 66)) return -1;
  if (mbedtls_mpi_read_binary(d, b, n)) return -1;
  return mbedtls_ecp_check_privkey(g, d);
}
static int write_d(const mbedtls_ecp_group * g, const mbedtls_mpi * d, uint8_t * out, size_t * n) {
  if (montgomery(g)) { *n = 32; return mbedtls_mpi_write_binary_le(d, out, 32); }
  *n = (g->nbits + 7) / 8;
  return mbedtls_mpi_write_binary(d, out, *n);
}
/* a compressed point (02 or 03, x): its y from the curve's equation,
   y^2 = x^3 + ax + b (p = 3 mod 4 for P-256, P-384, P-521: a root is
   (x^3 + ax + b)^((p + 1) / 4)); the uncompressed encoding written */
static int decompress(const mbedtls_ecp_group * g, const uint8_t * b, size_t n, uint8_t * out) {
  size_t pl = field_bytes(g);
  mbedtls_mpi x, r, t, e, y;
  int ok = -1;
  if (n != pl + 1 || (b[0] != 2 && b[0] != 3)) return -1;
  mbedtls_mpi_init(&x); mbedtls_mpi_init(&r); mbedtls_mpi_init(&t); mbedtls_mpi_init(&e); mbedtls_mpi_init(&y);
  if (mbedtls_mpi_read_binary(&x, b + 1, pl) || mbedtls_mpi_cmp_mpi(&x, &g->P) >= 0) goto done;
  /* r = x^3 + a x + b (a is -3 when mbedTLS keeps none) */
  if (mbedtls_mpi_mul_mpi(&r, &x, &x) || mbedtls_mpi_mod_mpi(&r, &r, &g->P) || mbedtls_mpi_mul_mpi(&r, &r, &x)) goto done;
  if (mbedtls_mpi_bitlen(&g->A) == 0) { if (mbedtls_mpi_mul_int(&t, &x, 3) || mbedtls_mpi_sub_mpi(&r, &r, &t)) goto done; }
  else if (mbedtls_mpi_mul_mpi(&t, &x, &g->A) || mbedtls_mpi_add_mpi(&r, &r, &t)) goto done;
  if (mbedtls_mpi_add_mpi(&r, &r, &g->B) || mbedtls_mpi_mod_mpi(&r, &r, &g->P)) goto done;
  if (mbedtls_mpi_add_int(&e, &g->P, 1) || mbedtls_mpi_shift_r(&e, 2) || mbedtls_mpi_exp_mod(&y, &r, &e, &g->P, NULL)) goto done;
  /* a root indeed (else x is no point's) */
  if (mbedtls_mpi_mul_mpi(&t, &y, &y) || mbedtls_mpi_mod_mpi(&t, &t, &g->P) || mbedtls_mpi_cmp_mpi(&t, &r)) goto done;
  if ((int)mbedtls_mpi_get_bit(&y, 0) != (b[0] & 1) && mbedtls_mpi_sub_mpi(&y, &g->P, &y)) goto done;
  out[0] = 4;
  if (mbedtls_mpi_write_binary(&x, out + 1, pl) || mbedtls_mpi_write_binary(&y, out + 1 + pl, pl)) goto done;
  ok = 0;
done:
  mbedtls_mpi_free(&x); mbedtls_mpi_free(&r); mbedtls_mpi_free(&t); mbedtls_mpi_free(&e); mbedtls_mpi_free(&y);
  return ok;
}
static int read_q(const mbedtls_ecp_group * g, mbedtls_ecp_point * q, const uint8_t * b, size_t n) {
  uint8_t full[160];
  if (montgomery(g) && n != 32) return -1;
  if (!montgomery(g) && n >= 1 && (b[0] == 2 || b[0] == 3)) {
    if (decompress(g, b, n, full)) return -1;
    b = full; n = 1 + 2 * field_bytes(g);
  }
  if (!montgomery(g) && (n < 1 || b[0] != 4)) return -1;
  if (mbedtls_ecp_point_read_binary(g, q, b, n)) return -1;
  /* (X25519: any 32 bytes a public key; a small order's gives an
     all-zero secret, refused there) */
  return montgomery(g) ? 0 : mbedtls_ecp_check_pubkey(g, q);
}
static JSValue write_q(JSContext * cx, const mbedtls_ecp_group * g, const mbedtls_ecp_point * q) {
  uint8_t out[160];
  size_t n = 0;
  if (mbedtls_ecp_point_write_binary(g, q, MBEDTLS_ECP_PF_UNCOMPRESSED, &n, out, sizeof out)) return fail(cx, "OperationError", "a point");
  return buf(cx, out, n);
}

static JSValue ec(args_t * a, const char * op) {
  JSContext * cx = a->cx;
  mbedtls_ecp_group g;
  mbedtls_mpi d, z, r, s;
  mbedtls_ecp_point q, q2;
  JSValue res = JS_EXCEPTION;
  mbedtls_ecp_group_id id = curve_of(str_arg(a, 1));
  uint8_t out[160];
  size_t on;
  if (id == MBEDTLS_ECP_DP_NONE) return fail(cx, "NotSupportedError", "a curve");
  mbedtls_ecp_group_init(&g); mbedtls_mpi_init(&d); mbedtls_mpi_init(&z); mbedtls_mpi_init(&r); mbedtls_mpi_init(&s);
  mbedtls_ecp_point_init(&q); mbedtls_ecp_point_init(&q2);
  if (mbedtls_ecp_group_load(&g, id)) { res = fail(cx, "OperationError", "the curve"); goto done; }
  if (!strcmp(op, "ec_generate")) {
    /* [d, Q] */
    if (mbedtls_ecp_gen_keypair(&g, &d, &q, rng, NULL) || write_d(&g, &d, out, &on)) { res = fail(cx, "OperationError", "key generation"); goto done; }
    res = JS_NewArray(cx);
    JS_SetPropertyUint32(cx, res, 0, buf(cx, out, on));
    JS_SetPropertyUint32(cx, res, 1, write_q(cx, &g, &q));
  } else if (!strcmp(op, "ec_public")) {
    /* d -> Q */
    const uint8_t * b; size_t n;
    if (bytes_arg(a, 2, &b, &n) < 0) goto done;
    if (read_d(&g, &d, b, n)) { res = fail(cx, "DataError", "not a private key of the curve"); goto done; }
    if (mbedtls_ecp_mul(&g, &q, &d, &g.G, rng, NULL)) { res = fail(cx, "OperationError", "the public key"); goto done; }
    res = write_q(cx, &g, &q);
  } else if (!strcmp(op, "ec_check")) {
    /* Q [, d]: a point of the curve (that d gives) */
    const uint8_t * b, * db; size_t n, dn;
    if (bytes_arg(a, 2, &b, &n) < 0) goto done;
    if (read_q(&g, &q, b, n)) { res = JS_FALSE; goto done; }
    if (a->argc > 3) {
      if (bytes_arg(a, 3, &db, &dn) < 0) goto done;
      if (read_d(&g, &d, db, dn) || mbedtls_ecp_mul(&g, &q2, &d, &g.G, rng, NULL) || mbedtls_ecp_point_cmp(&q, &q2)) { res = JS_FALSE; goto done; }
    }
    res = JS_TRUE;
  } else if (!strcmp(op, "ec_point")) {
    /* Q (compressed or not) -> Q uncompressed, if it is a point of the curve */
    const uint8_t * b; size_t n;
    if (bytes_arg(a, 2, &b, &n) < 0) goto done;
    if (read_q(&g, &q, b, n)) { res = fail(cx, "DataError", "not a point of the curve"); goto done; }
    res = write_q(cx, &g, &q);
  } else if (!strcmp(op, "ecdh")) {
    /* d, Q -> the shared secret (x) */
    const uint8_t * b, * qb; size_t n, qn, i, zero = 1;
    if (bytes_arg(a, 2, &b, &n) < 0 || bytes_arg(a, 3, &qb, &qn) < 0) goto done;
    if (read_d(&g, &d, b, n)) { res = fail(cx, "OperationError", "the private key"); goto done; }
    if (read_q(&g, &q, qb, qn)) { res = fail(cx, "OperationError", "the public key"); goto done; }
    if (mbedtls_ecdh_compute_shared(&g, &z, &q, &d, rng, NULL)) { res = fail(cx, "OperationError", "the shared secret"); goto done; }
    on = montgomery(&g) ? 32 : field_bytes(&g);
    if (montgomery(&g) ? mbedtls_mpi_write_binary_le(&z, out, on) : mbedtls_mpi_write_binary(&z, out, on)) { res = fail(cx, "OperationError", "the shared secret"); goto done; }
    for (i = 0; i < on; i++) if (out[i]) zero = 0;
    if (zero) { res = fail(cx, "OperationError", "an all-zero shared secret"); goto done; }
    res = buf(cx, out, on);
  } else if (!strcmp(op, "ecdsa_sign") || !strcmp(op, "ecdsa_verify")) {
    /* sign: hash, d, data -> r || s; verify: hash, Q, signature, data -> bool */
    const mbedtls_md_info_t * md = md_of(str_arg(a, 2) ? a->strs[a->nstr - 1] : "");
    const uint8_t * kb, * data, * sig = NULL; size_t kn, n, sn = 0, half = (g.nbits + 7) / 8;
    uint8_t h[64];
    int sign = !strcmp(op, "ecdsa_sign");
    if (!md || montgomery(&g)) { res = fail(cx, "NotSupportedError", "a hash"); goto done; }
    if (bytes_arg(a, 3, &kb, &kn) < 0) goto done;
    if (!sign && bytes_arg(a, 4, &sig, &sn) < 0) goto done;
    if (bytes_arg(a, sign ? 4 : 5, &data, &n) < 0) goto done;
    if (mbedtls_md(md, data, n, h)) { res = fail(cx, "OperationError", "the hash"); goto done; }
    if (sign) {
      if (read_d(&g, &d, kb, kn)) { res = fail(cx, "OperationError", "the private key"); goto done; }
      if (mbedtls_ecdsa_sign(&g, &r, &s, &d, h, mbedtls_md_get_size(md), rng, NULL)
          || mbedtls_mpi_write_binary(&r, out, half) || mbedtls_mpi_write_binary(&s, out + half, half)) { res = fail(cx, "OperationError", "signing"); goto done; }
      res = buf(cx, out, 2 * half);
    } else {
      if (read_q(&g, &q, kb, kn)) { res = fail(cx, "OperationError", "the public key"); goto done; }
      if (sn != 2 * half) { res = JS_FALSE; goto done; }
      mbedtls_mpi_read_binary(&r, sig, half); mbedtls_mpi_read_binary(&s, sig + half, half);
      res = mbedtls_ecdsa_verify(&g, h, mbedtls_md_get_size(md), &q, &r, &s) ? JS_FALSE : JS_TRUE;
    }
  } else res = fail(cx, "NotSupportedError", op);
done:
  mbedtls_ecp_group_free(&g); mbedtls_mpi_free(&d); mbedtls_mpi_free(&z); mbedtls_mpi_free(&r); mbedtls_mpi_free(&s);
  mbedtls_ecp_point_free(&q); mbedtls_ecp_point_free(&q2);
  return res;
}

/* ---- RSA ---- */
/* a key from its parts, big-endian: n, e (public), or n, e, d, p, q */
static int rsa_key(args_t * a, int i, int priv, mbedtls_rsa_context * c) {
  const uint8_t * p[5]; size_t n[5]; int k;
  for (k = 0; k < (priv ? 5 : 2); k++) if (bytes_arg(a, i + k, &p[k], &n[k]) < 0) return -2;
  if (mbedtls_rsa_import_raw(c, p[0], n[0], priv ? p[3] : NULL, priv ? n[3] : 0, priv ? p[4] : NULL, priv ? n[4] : 0,
                             priv ? p[2] : NULL, priv ? n[2] : 0, p[1], n[1])) return -1;
  if (mbedtls_rsa_complete(c)) return -1;
  return priv ? mbedtls_rsa_check_privkey(c) : mbedtls_rsa_check_pubkey(c);
}
static JSValue mpi_buf(JSContext * cx, const mbedtls_mpi * m) {
  size_t n = mbedtls_mpi_size(m);
  uint8_t * b = malloc(n ? n : 1);
  JSValue r;
  if (!b) return JS_ThrowOutOfMemory(cx);
  mbedtls_mpi_write_binary(m, b, n);
  r = buf(cx, b, n);
  free(b);
  return r;
}

static JSValue rsa(args_t * a, const char * op) {
  JSContext * cx = a->cx;
  mbedtls_rsa_context c;
  JSValue res = JS_EXCEPTION;
  int e;
  mbedtls_rsa_init(&c);
  if (!strcmp(op, "rsa_generate")) {
    /* bits, e -> [n, e, d, p, q, dp, dq, qi] */
    int64_t bits = 0, ex = 0;
    mbedtls_mpi N, P, Q, D, E, DP, DQ, QP;
    if (int_arg(a, 1, &bits) < 0 || int_arg(a, 2, &ex) < 0) goto done;
    if (bits < 256 || bits > 16384 || ex < 3 || ex > 0x7fffffff || !(ex & 1)) { res = fail(cx, "OperationError", "the modulus length or the public exponent"); goto done; }
    if (mbedtls_rsa_gen_key(&c, rng, NULL, (unsigned)bits, (int)ex)) { res = fail(cx, "OperationError", "key generation"); goto done; }
    mbedtls_mpi_init(&N); mbedtls_mpi_init(&P); mbedtls_mpi_init(&Q); mbedtls_mpi_init(&D); mbedtls_mpi_init(&E);
    mbedtls_mpi_init(&DP); mbedtls_mpi_init(&DQ); mbedtls_mpi_init(&QP);
    mbedtls_rsa_export(&c, &N, &P, &Q, &D, &E);
    mbedtls_rsa_export_crt(&c, &DP, &DQ, &QP);
    res = JS_NewArray(cx);
    JS_SetPropertyUint32(cx, res, 0, mpi_buf(cx, &N)); JS_SetPropertyUint32(cx, res, 1, mpi_buf(cx, &E));
    JS_SetPropertyUint32(cx, res, 2, mpi_buf(cx, &D)); JS_SetPropertyUint32(cx, res, 3, mpi_buf(cx, &P));
    JS_SetPropertyUint32(cx, res, 4, mpi_buf(cx, &Q)); JS_SetPropertyUint32(cx, res, 5, mpi_buf(cx, &DP));
    JS_SetPropertyUint32(cx, res, 6, mpi_buf(cx, &DQ)); JS_SetPropertyUint32(cx, res, 7, mpi_buf(cx, &QP));
    mbedtls_mpi_free(&N); mbedtls_mpi_free(&P); mbedtls_mpi_free(&Q); mbedtls_mpi_free(&D); mbedtls_mpi_free(&E);
    mbedtls_mpi_free(&DP); mbedtls_mpi_free(&DQ); mbedtls_mpi_free(&QP);
  } else if (!strcmp(op, "rsa_check")) {
    /* n, e [, d, p, q]: a consistent key -> [dp, dq, qi] (private), or [] */
    int priv = a->argc > 3;
    mbedtls_mpi DP, DQ, QP;
    if ((e = rsa_key(a, 1, priv, &c)) == -2) goto done;
    if (e) { res = fail(cx, "DataError", "not a valid RSA key"); goto done; }
    res = JS_NewArray(cx);
    if (priv) {
      mbedtls_mpi_init(&DP); mbedtls_mpi_init(&DQ); mbedtls_mpi_init(&QP);
      mbedtls_rsa_export_crt(&c, &DP, &DQ, &QP);
      JS_SetPropertyUint32(cx, res, 0, mpi_buf(cx, &DP)); JS_SetPropertyUint32(cx, res, 1, mpi_buf(cx, &DQ));
      JS_SetPropertyUint32(cx, res, 2, mpi_buf(cx, &QP));
      mbedtls_mpi_free(&DP); mbedtls_mpi_free(&DQ); mbedtls_mpi_free(&QP);
    }
  } else if (!strcmp(op, "rsa_sign") || !strcmp(op, "rsa_verify")) {
    /* sign: scheme, hash, salt length, n, e, d, p, q, data -> signature;
       verify: scheme, hash, salt length, n, e, signature, data -> bool */
    const char * scheme = str_arg(a, 1), * hn = str_arg(a, 2);
    const mbedtls_md_info_t * md = md_of(hn ? hn : "");
    int sign = !strcmp(op, "rsa_sign"), pss;
    int64_t salt = 0;
    const uint8_t * data, * sig = NULL; size_t n, sn = 0;
    uint8_t h[64], * out;
    if (!scheme || !md || int_arg(a, 3, &salt) < 0) { if (!JS_HasException(cx)) res = fail(cx, "NotSupportedError", "a hash"); goto done; }
    pss = !strcmp(scheme, "PSS");
    if ((e = rsa_key(a, 4, sign, &c)) == -2) goto done;
    if (e) { res = fail(cx, "OperationError", "the key"); goto done; }
    if (!sign && bytes_arg(a, 6, &sig, &sn) < 0) goto done;
    if (bytes_arg(a, sign ? 9 : 7, &data, &n) < 0) goto done;
    if (mbedtls_md(md, data, n, h)) { res = fail(cx, "OperationError", "the hash"); goto done; }
    mbedtls_rsa_set_padding(&c, pss ? MBEDTLS_RSA_PKCS_V21 : MBEDTLS_RSA_PKCS_V15, mbedtls_md_get_type(md));
    if (sign) {
      out = malloc(mbedtls_rsa_get_len(&c));
      if (!out) { res = JS_ThrowOutOfMemory(cx); goto done; }
      if (pss ? mbedtls_rsa_rsassa_pss_sign_ext(&c, rng, NULL, mbedtls_md_get_type(md), mbedtls_md_get_size(md), h, (int)salt, out)
              : mbedtls_rsa_rsassa_pkcs1_v15_sign(&c, rng, NULL, mbedtls_md_get_type(md), mbedtls_md_get_size(md), h, out))
        res = fail(cx, "OperationError", "signing (the salt too long for the key?)");
      else res = buf(cx, out, mbedtls_rsa_get_len(&c));
      free(out);
    } else {
      if (sn != mbedtls_rsa_get_len(&c)) { res = JS_FALSE; goto done; }
      res = (pss ? mbedtls_rsa_rsassa_pss_verify_ext(&c, mbedtls_md_get_type(md), mbedtls_md_get_size(md), h,
                                                     mbedtls_md_get_type(md), (int)salt, sig)
                 : mbedtls_rsa_rsassa_pkcs1_v15_verify(&c, mbedtls_md_get_type(md), mbedtls_md_get_size(md), h, sig))
        ? JS_FALSE : JS_TRUE;
    }
  } else if (!strcmp(op, "rsa_oaep")) {
    /* enc (1), hash, label, n, e [, d, p, q], data */
    int64_t enc = 0;
    const char * hn;
    const mbedtls_md_info_t * md;
    const uint8_t * label, * data; size_t ln, n, on = 0;
    uint8_t * out;
    if (int_arg(a, 1, &enc) < 0 || !(hn = str_arg(a, 2)) || bytes_arg(a, 3, &label, &ln) < 0) goto done;
    if (!(md = md_of(hn))) { res = fail(cx, "NotSupportedError", "a hash"); goto done; }
    if ((e = rsa_key(a, 4, !enc, &c)) == -2) goto done;
    if (e) { res = fail(cx, "OperationError", "the key"); goto done; }
    if (bytes_arg(a, enc ? 6 : 9, &data, &n) < 0) goto done;
    mbedtls_rsa_set_padding(&c, MBEDTLS_RSA_PKCS_V21, mbedtls_md_get_type(md));
    out = malloc(mbedtls_rsa_get_len(&c));
    if (!out) { res = JS_ThrowOutOfMemory(cx); goto done; }
    if (enc ? mbedtls_rsa_rsaes_oaep_encrypt(&c, rng, NULL, label, ln, n, data, out)
            : (n != mbedtls_rsa_get_len(&c) ? -1
               : mbedtls_rsa_rsaes_oaep_decrypt(&c, rng, NULL, label, ln, &on, data, out, mbedtls_rsa_get_len(&c))))
      res = fail(cx, "OperationError", enc ? "the data is too long for the key" : "decryption failed");
    else res = buf(cx, out, enc ? mbedtls_rsa_get_len(&c) : on);
    free(out);
  } else res = fail(cx, "NotSupportedError", op);
done:
  mbedtls_rsa_free(&c);
  return res;
}


/* ---- Ed25519 (RFC 8032 5.1; mbedTLS has none): the twisted Edwards
   curve -x^2 + y^2 = 1 + d x^2 y^2 over 2^255 - 19, in extended
   coordinates (X, Y, Z, T), on mbedTLS's bignums ---- */
typedef struct { mbedtls_mpi X, Y, Z, T; } edp;
static mbedtls_mpi ed_p, ed_d2, ed_l, ed_sqrtm1;
static edp ed_b;
static int ed_ready;
static void edp_init(edp * a) { mbedtls_mpi_init(&a->X); mbedtls_mpi_init(&a->Y); mbedtls_mpi_init(&a->Z); mbedtls_mpi_init(&a->T); }
static void edp_free(edp * a) { mbedtls_mpi_free(&a->X); mbedtls_mpi_free(&a->Y); mbedtls_mpi_free(&a->Z); mbedtls_mpi_free(&a->T); }
/* r = a * b mod p, r = a + b, r = a - b (mod p) */
static int fmul(mbedtls_mpi * r, const mbedtls_mpi * a, const mbedtls_mpi * b) { return mbedtls_mpi_mul_mpi(r, a, b) || mbedtls_mpi_mod_mpi(r, r, &ed_p); }
static int fadd(mbedtls_mpi * r, const mbedtls_mpi * a, const mbedtls_mpi * b) { return mbedtls_mpi_add_mpi(r, a, b) || mbedtls_mpi_mod_mpi(r, r, &ed_p); }
static int fsub(mbedtls_mpi * r, const mbedtls_mpi * a, const mbedtls_mpi * b) { return mbedtls_mpi_sub_mpi(r, a, b) || mbedtls_mpi_mod_mpi(r, r, &ed_p); }
/* r = a + b (add-2008-hwcd-3; doubling too) */
static int ed_add(edp * r, const edp * a, const edp * b) {
  mbedtls_mpi A, B, C, D, E, F, G, H, t;
  int e;
  mbedtls_mpi_init(&A); mbedtls_mpi_init(&B); mbedtls_mpi_init(&C); mbedtls_mpi_init(&D); mbedtls_mpi_init(&E);
  mbedtls_mpi_init(&F); mbedtls_mpi_init(&G); mbedtls_mpi_init(&H); mbedtls_mpi_init(&t);
  e = fsub(&A, &a->Y, &a->X) || fsub(&t, &b->Y, &b->X) || fmul(&A, &A, &t)
      || fadd(&B, &a->Y, &a->X) || fadd(&t, &b->Y, &b->X) || fmul(&B, &B, &t)
      || fmul(&C, &a->T, &b->T) || fmul(&C, &C, &ed_d2)
      || fmul(&D, &a->Z, &b->Z) || fadd(&D, &D, &D)
      || fsub(&E, &B, &A) || fsub(&F, &D, &C) || fadd(&G, &D, &C) || fadd(&H, &B, &A)
      || fmul(&r->X, &E, &F) || fmul(&r->Y, &G, &H) || fmul(&r->T, &E, &H) || fmul(&r->Z, &F, &G);
  mbedtls_mpi_free(&A); mbedtls_mpi_free(&B); mbedtls_mpi_free(&C); mbedtls_mpi_free(&D); mbedtls_mpi_free(&E);
  mbedtls_mpi_free(&F); mbedtls_mpi_free(&G); mbedtls_mpi_free(&H); mbedtls_mpi_free(&t);
  return e;
}
static int edp_copy(edp * r, const edp * a) {
  return mbedtls_mpi_copy(&r->X, &a->X) || mbedtls_mpi_copy(&r->Y, &a->Y) || mbedtls_mpi_copy(&r->Z, &a->Z) || mbedtls_mpi_copy(&r->T, &a->T);
}
/* r = k * a (double and add, from the top bit) */
static int ed_mul(edp * r, const mbedtls_mpi * k, const edp * a) {
  edp q;
  int i, e = 0;
  edp_init(&q);
  e = mbedtls_mpi_lset(&q.X, 0) || mbedtls_mpi_lset(&q.Y, 1) || mbedtls_mpi_lset(&q.Z, 1) || mbedtls_mpi_lset(&q.T, 0);
  for (i = (int)mbedtls_mpi_bitlen(k) - 1; i >= 0 && !e; i--) {
    e = ed_add(&q, &q, &q);
    if (!e && mbedtls_mpi_get_bit(k, (size_t)i)) e = ed_add(&q, &q, a);
  }
  if (!e) e = edp_copy(r, &q);
  edp_free(&q);
  return e;
}
/* a point's encoding: y, little-endian, x's low bit in the top bit */
static int ed_encode(const edp * a, uint8_t out[32]) {
  mbedtls_mpi zi, x, y;
  int e;
  mbedtls_mpi_init(&zi); mbedtls_mpi_init(&x); mbedtls_mpi_init(&y);
  e = mbedtls_mpi_inv_mod(&zi, &a->Z, &ed_p) || fmul(&x, &a->X, &zi) || fmul(&y, &a->Y, &zi)
      || mbedtls_mpi_write_binary_le(&y, out, 32);
  if (!e && mbedtls_mpi_get_bit(&x, 0)) out[31] |= 0x80;
  mbedtls_mpi_free(&zi); mbedtls_mpi_free(&x); mbedtls_mpi_free(&y);
  return e;
}
/* its decoding (5.1.3): x from y, x^2 = (y^2 - 1) / (d y^2 + 1) */
static int ed_decode(edp * r, const uint8_t in[32]) {
  uint8_t b[32];
  int sign = in[31] >> 7, e = -1;
  mbedtls_mpi y, u, v, x, t, ex, d;
  memcpy(b, in, 32); b[31] &= 0x7f;
  mbedtls_mpi_init(&y); mbedtls_mpi_init(&u); mbedtls_mpi_init(&v); mbedtls_mpi_init(&x); mbedtls_mpi_init(&t);
  mbedtls_mpi_init(&ex); mbedtls_mpi_init(&d);
  /* (a y not below p: taken mod p, as the verifiers WPT follows do) */
  if (mbedtls_mpi_read_binary_le(&y, b, 32) || mbedtls_mpi_mod_mpi(&y, &y, &ed_p)) goto done;
  /* d = d2 / 2 */
  if (mbedtls_mpi_copy(&d, &ed_d2) || mbedtls_mpi_lset(&t, 2) || mbedtls_mpi_inv_mod(&t, &t, &ed_p) || fmul(&d, &d, &t)) goto done;
  if (fmul(&u, &y, &y) || mbedtls_mpi_lset(&t, 1) || fmul(&v, &u, &d) || fadd(&v, &v, &t) || fsub(&u, &u, &t)) goto done;
  /* x = u v^3 (u v^7)^((p - 5) / 8) */
  if (mbedtls_mpi_sub_int(&ex, &ed_p, 5) || mbedtls_mpi_shift_r(&ex, 3)) goto done;
  if (fmul(&t, &v, &v) || fmul(&t, &t, &v) || fmul(&x, &t, &t) || fmul(&x, &x, &v) || fmul(&x, &x, &u)
      || mbedtls_mpi_exp_mod(&x, &x, &ex, &ed_p, NULL) || fmul(&x, &x, &t) || fmul(&x, &x, &u)) goto done;
  /* v x^2 = u, or -u (then x times sqrt(-1)); else no point */
  if (fmul(&t, &x, &x) || fmul(&t, &t, &v)) goto done;
  if (mbedtls_mpi_cmp_mpi(&t, &u) != 0) {
    if (fadd(&t, &t, &u) || mbedtls_mpi_cmp_int(&t, 0) != 0 || fmul(&x, &x, &ed_sqrtm1)) goto done;
  }
  if (mbedtls_mpi_cmp_int(&x, 0) == 0 && sign) goto done;
  if ((int)mbedtls_mpi_get_bit(&x, 0) != sign && mbedtls_mpi_sub_mpi(&x, &ed_p, &x)) goto done;
  if (mbedtls_mpi_copy(&r->X, &x) || mbedtls_mpi_copy(&r->Y, &y) || mbedtls_mpi_lset(&r->Z, 1) || fmul(&r->T, &x, &y)) goto done;
  e = 0;
done:
  mbedtls_mpi_free(&y); mbedtls_mpi_free(&u); mbedtls_mpi_free(&v); mbedtls_mpi_free(&x); mbedtls_mpi_free(&t);
  mbedtls_mpi_free(&ex); mbedtls_mpi_free(&d);
  return e;
}
/* (once, whichever of jsd's threads comes first; read only after) */
static pthread_mutex_t ed_lk = PTHREAD_MUTEX_INITIALIZER;
static int ed_setup_locked(void);
static int ed_setup(void) {
  int e;
  if (__atomic_load_n(&ed_ready, __ATOMIC_ACQUIRE)) return 0;
  pthread_mutex_lock(&ed_lk);
  e = ed_setup_locked();
  pthread_mutex_unlock(&ed_lk);
  return e;
}
static int ed_setup_locked(void) {
  /* B's y = 4/5; its x positive (even) */
  static const uint8_t by[32] = { 0x58, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66,
                                  0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66 };
  mbedtls_mpi t;
  int e;
  if (ed_ready) return 0;
  mbedtls_mpi_init(&ed_p); mbedtls_mpi_init(&ed_d2); mbedtls_mpi_init(&ed_l); mbedtls_mpi_init(&ed_sqrtm1); mbedtls_mpi_init(&t);
  edp_init(&ed_b);
  e = mbedtls_mpi_lset(&ed_p, 1) || mbedtls_mpi_shift_l(&ed_p, 255) || mbedtls_mpi_sub_int(&ed_p, &ed_p, 19)
      /* d = -121665 / 121666, 2d kept */
      || mbedtls_mpi_lset(&t, 121666) || mbedtls_mpi_inv_mod(&t, &t, &ed_p) || mbedtls_mpi_lset(&ed_d2, -121665)
      || fmul(&ed_d2, &ed_d2, &t) || fadd(&ed_d2, &ed_d2, &ed_d2)
      /* L = 2^252 + 27742317777372353535851937790883648493 */
      || mbedtls_mpi_read_string(&ed_l, 16, "1000000000000000000000000000000014DEF9DEA2F79CD65812631A5CF5D3ED")
      /* sqrt(-1) = 2^((p - 1) / 4) */
      || mbedtls_mpi_sub_int(&t, &ed_p, 1) || mbedtls_mpi_shift_r(&t, 2) || mbedtls_mpi_lset(&ed_sqrtm1, 2)
      || mbedtls_mpi_exp_mod(&ed_sqrtm1, &ed_sqrtm1, &t, &ed_p, NULL)
      || ed_decode(&ed_b, by);
  mbedtls_mpi_free(&t);
  if (!e) __atomic_store_n(&ed_ready, 1, __ATOMIC_RELEASE);
  return e;
}
/* SHA-512 of up to three parts, reduced mod L (little-endian) */
static int ed_hash_l(mbedtls_mpi * r, const uint8_t * a, size_t an, const uint8_t * b, size_t bn, const uint8_t * c, size_t cn) {
  mbedtls_md_context_t m;
  uint8_t h[64];
  int e;
  mbedtls_md_init(&m);
  e = mbedtls_md_setup(&m, mbedtls_md_info_from_type(MBEDTLS_MD_SHA512), 0) || mbedtls_md_starts(&m)
      || mbedtls_md_update(&m, a, an) || (bn && mbedtls_md_update(&m, b, bn)) || (cn && mbedtls_md_update(&m, c, cn))
      || mbedtls_md_finish(&m, h) || mbedtls_mpi_read_binary_le(r, h, 64) || mbedtls_mpi_mod_mpi(r, r, &ed_l);
  mbedtls_md_free(&m);
  return e;
}
/* a seed's secret scalar (clamped) and prefix (5.1.5) */
static int ed_expand(const uint8_t seed[32], mbedtls_mpi * a, uint8_t prefix[32]) {
  uint8_t h[64];
  if (mbedtls_md(mbedtls_md_info_from_type(MBEDTLS_MD_SHA512), seed, 32, h)) return -1;
  h[0] &= 248; h[31] &= 127; h[31] |= 64;
  memcpy(prefix, h + 32, 32);
  return mbedtls_mpi_read_binary_le(a, h, 32);
}

static JSValue ed25519(args_t * a, const char * op) {
  JSContext * cx = a->cx;
  const uint8_t * k, * data = NULL, * sig = NULL; size_t kn, n = 0, sn = 0;
  mbedtls_mpi s, r, h;
  edp A, R, P;
  uint8_t pub[32], prefix[32], out[64];
  JSValue res = JS_EXCEPTION;
  if (ed_setup()) return fail(cx, "OperationError", "Ed25519");
  if (bytes_arg(a, 1, &k, &kn) < 0) return JS_EXCEPTION;
  if (kn != 32) return fail(cx, "DataError", "an Ed25519 key is 32 bytes");
  mbedtls_mpi_init(&s); mbedtls_mpi_init(&r); mbedtls_mpi_init(&h); edp_init(&A); edp_init(&R); edp_init(&P);
  if (!strcmp(op, "ed_public")) {
    /* seed -> public key */
    if (ed_expand(k, &s, prefix) || ed_mul(&A, &s, &ed_b) || ed_encode(&A, pub)) { res = fail(cx, "OperationError", "the public key"); goto done; }
    res = buf(cx, pub, 32);
  } else if (!strcmp(op, "ed_check")) {
    /* a public key: a point's encoding */
    res = ed_decode(&A, k) ? JS_FALSE : JS_TRUE;
  } else if (!strcmp(op, "ed_sign")) {
    /* seed, data -> R || S */
    if (bytes_arg(a, 2, &data, &n) < 0) goto done;
    if (ed_expand(k, &s, prefix) || ed_mul(&A, &s, &ed_b) || ed_encode(&A, pub)
        || ed_hash_l(&r, prefix, 32, data, n, NULL, 0) || ed_mul(&R, &r, &ed_b) || ed_encode(&R, out)
        || ed_hash_l(&h, out, 32, pub, 32, data, n)
        || mbedtls_mpi_mul_mpi(&h, &h, &s) || mbedtls_mpi_add_mpi(&h, &h, &r) || mbedtls_mpi_mod_mpi(&h, &h, &ed_l)
        || mbedtls_mpi_write_binary_le(&h, out + 32, 32)) { res = fail(cx, "OperationError", "signing"); goto done; }
    res = buf(cx, out, 64);
  } else if (!strcmp(op, "ed_verify")) {
    /* public key, signature, data -> bool: [S]B - [k]A encodes as R */
    if (bytes_arg(a, 2, &sig, &sn) < 0 || bytes_arg(a, 3, &data, &n) < 0) goto done;
    res = JS_FALSE;
    if (sn != 64 || ed_decode(&A, k)) goto done;
    /* a public key of small order ([8]A the identity): no signature verifies */
    {
      mbedtls_mpi eight;
      uint8_t idn[32];
      int small;
      mbedtls_mpi_init(&eight);
      small = mbedtls_mpi_lset(&eight, 8) || ed_mul(&P, &eight, &A) || ed_encode(&P, idn);
      mbedtls_mpi_free(&eight);
      if (!small) { int i; small = idn[0] == 1; for (i = 1; i < 32 && small; i++) small = idn[i] == 0; }
      if (small) goto done;
    }
    if (mbedtls_mpi_read_binary_le(&s, sig + 32, 32) || mbedtls_mpi_cmp_mpi(&s, &ed_l) >= 0) goto done;
    if (ed_hash_l(&h, sig, 32, k, 32, data, n) || ed_mul(&R, &s, &ed_b) || ed_mul(&P, &h, &A)) goto done;
    /* -P: (-X, Y, Z, -T) */
    if (mbedtls_mpi_sub_mpi(&P.X, &ed_p, &P.X) || mbedtls_mpi_mod_mpi(&P.X, &P.X, &ed_p)
        || mbedtls_mpi_sub_mpi(&P.T, &ed_p, &P.T) || mbedtls_mpi_mod_mpi(&P.T, &P.T, &ed_p)
        || ed_add(&R, &R, &P) || ed_encode(&R, out)) goto done;
    res = memcmp(out, sig, 32) ? JS_FALSE : JS_TRUE;
  } else res = fail(cx, "NotSupportedError", op);
done:
  mbedtls_mpi_free(&s); mbedtls_mpi_free(&r); mbedtls_mpi_free(&h); edp_free(&A); edp_free(&R); edp_free(&P);
  return res;
}

/* ---- digests, MACs, key derivation ---- */
static JSValue hashes(args_t * a, const char * op) {
  JSContext * cx = a->cx;
  const char * hn = str_arg(a, 1);
  const mbedtls_md_info_t * md = md_of(hn ? hn : "");
  uint8_t out[64];
  if (!md) return JS_HasException(cx) ? JS_EXCEPTION : fail(cx, "NotSupportedError", "a hash");
  if (!strcmp(op, "digest")) {
    const uint8_t * d; size_t n;
    if (bytes_arg(a, 2, &d, &n) < 0) return JS_EXCEPTION;
    if (mbedtls_md(md, d, n, out)) return fail(cx, "OperationError", "the digest");
    return buf(cx, out, mbedtls_md_get_size(md));
  }
  if (!strcmp(op, "hmac")) {
    const uint8_t * k, * d; size_t kn, n;
    if (bytes_arg(a, 2, &k, &kn) < 0 || bytes_arg(a, 3, &d, &n) < 0) return JS_EXCEPTION;
    if (mbedtls_md_hmac(md, k, kn, d, n, out)) return fail(cx, "OperationError", "the MAC");
    return buf(cx, out, mbedtls_md_get_size(md));
  }
  if (!strcmp(op, "pbkdf2") || !strcmp(op, "hkdf")) {
    /* pbkdf2: hash, password, salt, iterations, bytes; hkdf: hash, key, salt, info, bytes */
    const uint8_t * k, * s, * info = NULL; size_t kn, sn, in = 0;
    int64_t iters = 0, len = 0;
    uint8_t * o;
    JSValue r;
    int pb = !strcmp(op, "pbkdf2");
    if (bytes_arg(a, 2, &k, &kn) < 0 || bytes_arg(a, 3, &s, &sn) < 0) return JS_EXCEPTION;
    if (pb ? int_arg(a, 4, &iters) < 0 : bytes_arg(a, 4, &info, &in) < 0) return JS_EXCEPTION;
    if (int_arg(a, 5, &len) < 0) return JS_EXCEPTION;
    if (len < 0 || len > (1 << 24)) return fail(cx, "OperationError", "a length");
    o = malloc(len ? (size_t)len : 1);
    if (!o) return JS_ThrowOutOfMemory(cx);
    if (pb ? (iters < 1 || iters > 0xffffffffLL
              || mbedtls_pkcs5_pbkdf2_hmac_ext(mbedtls_md_get_type(md), k, kn, s, sn, (unsigned)iters, (uint32_t)len, o))
           : mbedtls_hkdf(md, s, sn, k, kn, info, in, o, (size_t)len))
      r = fail(cx, "OperationError", pb ? "PBKDF2" : "HKDF (too long?)");
    else r = buf(cx, o, (size_t)len);
    free(o);
    return r;
  }
  return fail(cx, "NotSupportedError", op);
}

JSValue webcrypto_call(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv) {
  args_t a = { cx, argc, argv, { 0 }, 0 };
  const char * op;
  JSValue r;
  int i;
  (void)this_val;
  if (argc < 1 || !(op = str_arg(&a, 0))) return JS_ThrowTypeError(cx, "__crypto: no operation");
  if (!strcmp(op, "digest") || !strcmp(op, "hmac") || !strcmp(op, "pbkdf2") || !strcmp(op, "hkdf")) r = hashes(&a, op);
  else if (!strcmp(op, "aes")) r = aes(&a);
  else if (!strncmp(op, "ed_", 3)) r = ed25519(&a, op);
  else if (!strncmp(op, "ec", 2)) r = ec(&a, op);
  else if (!strncmp(op, "rsa_", 4)) r = rsa(&a, op);
  else r = fail(cx, "NotSupportedError", op);
  for (i = 0; i < a.nstr; i++) JS_FreeCString(cx, a.strs[i]);
  return r;
}
