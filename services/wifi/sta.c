/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * sta.c: a soft MAC's station on the host (sta.h says what). Written from
 * ath5kd's host side (../ath5k/ath5kd.c: its beacons' parsing, joining,
 * data frames, wifi/1, wifi.env, the link's watch), which was athd's,
 * which was iwmd's; the radio is the driver's (struct sta_radio). athd
 * and ath5kd keep their own copies for now (each tried on its card).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include "sta.h"
#include "wpa.h"
#include "ccmp.h"

static const struct sta_radio * R;

/* ---- the log ---- */

static FILE * trace;
static char prefix[24] = "sta";

static void say_line(int to_log, const char * fmt, va_list ap)
{
  char line[1024];
  int n;
  vsnprintf(line, sizeof line, fmt, ap);
  n = (int)strlen(line);
  while (n > 0 && line[n - 1] == '\n') line[--n] = 0;
  /* (the log's lines 320 bytes at most, as before; the record's whole) */
  if (to_log) mynos_log("%s: %.*s\n", prefix, 319, line);
  if (trace) { fprintf(trace, "%s\n", line); fflush(trace); }
}

void sta_say(const char * fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  say_line(1, fmt, ap);
  va_end(ap);
}

void sta_note(const char * fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  say_line(0, fmt, ap);
  va_end(ap);
}

#define say sta_say
#define note sta_note

void sta_log_open(const char * name, const char * record)
{
  char dir[200], path[260];
  snprintf(prefix, sizeof prefix, "%s", name);
  if (mynos_hwinfoDir(dir, sizeof dir) == 0) {
    snprintf(path, sizeof path, "%s/%s", dir, record);
    trace = fopen(path, "w");
  }
}

void sta_log_close(void)
{
  if (trace) fclose(trace);
  trace = NULL;
}

const char * sta_masked(const uint8_t * a)
{
  static char s[4][24];
  static int k;
  k = (k + 1) % 4;
  snprintf(s[k], sizeof s[k], "%02x:%02x:%02x:xx:xx:xx", a[0], a[1], a[2]);
  return s[k];
}

long long sta_now_us(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000000LL + ts.tv_nsec / 1000;
}

#define now_us sta_now_us

uint8_t sta_mac[6];

/* ---- the rates ---- */

const struct sta_rate sta_rates[STA_NRATES] = {
  { 2, 1000, 1 },    { 4, 2000, 1 },    { 11, 5500, 1 },   { 12, 6000, 0 },
  { 18, 9000, 0 },   { 22, 11000, 1 },  { 24, 12000, 0 },  { 36, 18000, 0 },
  { 48, 24000, 0 },  { 72, 36000, 0 },  { 96, 48000, 0 },  { 108, 54000, 0 },
};

/* ---- the networks heard ---- */

struct bss {
  uint8_t bssid[6];
  char ssid[33];
  int channel, rssi, secured, group;            /* secured: 0 open, 1 WEP or WPA1, 2 WPA2 (wifi/1's); group: RSN's cipher */
  char sec[24];                                 /* the security as said: WPA2-PSK, open, ... */
  uint16_t bintval, cap;                        /* the beacon interval (TU), the capabilities */
  uint8_t rates[16];                            /* (in 500 kb/s, 0x80 basic) */
  int nrates, ht, wmm, psk;
  uint8_t dtim_period;
  int beacons;
};
#define MAX_BSS 64
static struct bss bsses[MAX_BSS];
static int nbss;
static long long scanned_at;                    /* (the list's last scan) */
#define SCAN_OLD_US 15000000LL                  /* (an older list: scanned again before a join, as a
                                                   router started again may be on another channel;
                                                   the retries, every 20 s, always: mynos-hgx9) */
static pthread_mutex_t qlock = PTHREAD_MUTEX_INITIALIZER;
static int ch_frames[STA_NCHAN + 1], ch_beacons[STA_NCHAN + 1], scan_ch;

/* the link, joined or joining */
enum { L_IDLE, L_AUTH, L_ASSOC, L_KEYS, L_RUN };
static struct {
  int state;
  struct bss b;                                 /* the network, as its beacons told */
  char ssid[33];
  volatile int got_auth, got_assoc, got_probe, auth_status, assoc_status;
  uint16_t aid;
  int rsn, have_ptk, have_gtk, gtk_idx;
  uint8_t tk[16], gtk[16];
  uint64_t tx_pn;
  int rssi, count;                              /* the AP's signal; connections so far */
  volatile int lost;                            /* deauthenticated, disassociated, its beacons lost: why */
  long long last_beacon;                        /* (now_us) */
  long long up;                                 /* when it came up */
} lk;

/* the AKM suites of an RSN or WPA element: PSK, 802.1X, SAE */
static void akms(const uint8_t * v, int l, int at, const uint8_t * oui, int * psk, int * eap, int * sae)
{
  int pc, ac, k;
  at += 4;                                      /* (past the group cipher) */
  if (at + 2 > l) return;
  pc = v[at] | v[at + 1] << 8;
  at += 2 + 4 * pc;
  if (at + 2 > l) return;
  ac = v[at] | v[at + 1] << 8;
  at += 2;
  for (k = 0; k < ac && at + 4 <= l; k++, at += 4)
    if (!memcmp(v + at, oui, 3)) {
      if (v[at + 3] == 2 || v[at + 3] == 6) *psk = 1;
      else if (v[at + 3] == 1 || v[at + 3] == 5) *eap = 1;
      else if (v[at + 3] == 8) *sae = 1;
    }
}

/* a beacon or a probe response: its network kept (its strongest) */
static void rx_beacon(const uint8_t * f, int len, int rssi)
{
  static const uint8_t rsn_oui[3] = { 0x00, 0x0f, 0xac }, wpa_oui[3] = { 0x00, 0x50, 0xf2 };
  int at, i, ch = 0, privacy, rsn = 0, wpa = 0, psk = 0, eap = 0, sae = 0, secured, group = 0, nr = 0, ht = 0, wmm = 0, dp = 0;
  char ssid[33] = "", sec[24];
  uint8_t rates[16];
  if (len < 36) return;
  privacy = (f[34] & 0x10) != 0;               /* (the capability's privacy bit) */
  for (at = 36; at + 2 <= len && at + 2 + f[at + 1] <= len; at += 2 + f[at + 1]) {
    int t = f[at], l = f[at + 1], k;
    const uint8_t * v = f + at + 2;
    if (t == 0 && l <= 32) {
      int named = 0;
      for (k = 0; k < l; k++) named |= v[k] != 0;
      if (named) { memcpy(ssid, v, (size_t)l); ssid[l] = 0; }
    } else if (t == 3 && l == 1) ch = v[0];
    else if ((t == 1 || t == 50) && l) { for (k = 0; k < l && nr < 16; k++) rates[nr++] = v[k]; }
    else if (t == 5 && l >= 2) dp = v[1];
    else if (t == 45 && l >= 26) ht = 1;
    else if (t == 48 && l >= 2) {
      rsn = 1;
      if (l >= 6 && v[2] == 0x00 && v[3] == 0x0f && v[4] == 0xac) group = v[5];
      akms(v, l, 2, rsn_oui, &psk, &eap, &sae);
    } else if (t == 221 && l >= 7 && !memcmp(v, wpa_oui, 3) && v[3] == 2 && v[4] <= 1) wmm = 1;   /* (WMM's information or parameter element: beacons carry the latter) */
    else if (t == 221 && l >= 8 && !memcmp(v, wpa_oui, 3) && v[3] == 1) { wpa = 1; akms(v + 4, l - 4, 2, wpa_oui, &psk, &eap, &sae); }
  }
  if (rsn) {
    secured = 2;
    snprintf(sec, sizeof sec, "%s%s", sae && psk ? "WPA2/WPA3-PSK" : sae ? "WPA3-SAE" : eap && !psk ? "WPA2-EAP" : "WPA2-PSK",
             wpa ? " (+WPA)" : "");
  } else if (wpa) { secured = 1; snprintf(sec, sizeof sec, "%s", eap && !psk ? "WPA-EAP" : "WPA-PSK"); }
  else if (privacy) { secured = 1; snprintf(sec, sizeof sec, "WEP"); }
  else { secured = 0; snprintf(sec, sizeof sec, "open"); }
  for (i = 0; i < (int)strlen(ssid); i++) if ((unsigned char)ssid[i] < 32) ssid[i] = '?';
  if (!ch) ch = scan_ch;
  pthread_mutex_lock(&qlock);
  if (lk.state != L_IDLE && !memcmp(f + 16, lk.b.bssid, 6)) {    /* (our access point's: alive) */
    lk.last_beacon = now_us();
    if (rssi > -256) lk.rssi = rssi;
  }
  for (i = 0; i < nbss; i++) if (!memcmp(bsses[i].bssid, f + 16, 6)) break;
  if (i == nbss) {
    if (nbss == MAX_BSS) { pthread_mutex_unlock(&qlock); return; }
    memset(&bsses[i], 0, sizeof bsses[i]);
    memcpy(bsses[i].bssid, f + 16, 6);
    bsses[i].rssi = -256;
    nbss++;
  }
  {
    struct bss * x = &bsses[i];
    if (ssid[0]) memcpy(x->ssid, ssid, sizeof ssid);
    x->channel = ch;
    if (rssi > x->rssi) x->rssi = rssi;
    x->secured = secured;
    x->group = group;
    x->psk = psk;
    memcpy(x->sec, sec, sizeof sec);
    x->bintval = (uint16_t)(f[32] | f[33] << 8);
    x->cap = (uint16_t)(f[34] | f[35] << 8);
    if (nr) { memcpy(x->rates, rates, (size_t)nr); x->nrates = nr; }
    x->ht = ht;
    x->wmm = wmm;
    if (dp) x->dtim_period = (uint8_t)dp;
    x->beacons++;
  }
  pthread_mutex_unlock(&qlock);
}

static void rx_join_mgmt(const uint8_t * f, int len);
static void rx_data(const uint8_t * f, int len, int rssi);

/* the link's counters, said each 10 s (and reset) */
static unsigned rx_frames, rx_mgmt, rx_tonetd, rx_undecrypted, rx_dropped, tx_ok, tx_fail, tx_unqueued;
static unsigned rx_amsdu, rx_amsdu_subs, rx_amsdu_bad, ba_declined;

/* 802.11n (the driver's ht_cap): our element, whether this link uses it,
   whether the access point refused an association with it (the next
   join without) */
static uint8_t ht_elem[40];
static int ht_len, ht_on, ht_refused;

/* block ack sessions (the driver's ht_cap's *ba): accepted on this link,
   one reordering window per TID (0 to 7) the access point began one
   for, its frames held until those before them came (or 100 ms, or a
   BAR) */
#define BA_WIN 64
#define BA_FRAME 1700
struct reord {
  int on, head, size, held;
  uint8_t * buf;                                /* BA_WIN frames of BA_FRAME */
  int len[BA_WIN];
  long long since[BA_WIN];
  uint8_t have[BA_WIN], amsdu[BA_WIN], da[BA_WIN][6], sa[BA_WIN][6];
};
static struct reord ro[8];
static int ba_ok;
static unsigned ba_accepted, ba_ended, ba_inorder, ba_held, ba_old, ba_dup, ba_holes, ba_late, ba_bars;

/* the data's diagnostics, said each 10 s: why frames were dropped, the
   access point's retries, its sequence numbers' gaps (frames it sent
   that never came), the pauses of a flowing link (over 100 ms after
   frames 20 ms apart or less) and those that began within 50 ms of its
   block ack request */
static unsigned d_short, d_nokey, d_clear, d_llc, d_long, d_retrybit, d_copies, d_gaps;
/* the unicast data by TID (16: not QoS), those of a TID with a session,
   the BARs from the access point; after a session begins, its first
   frames said (their header's flags, never an address) */
static unsigned d_by_tid[17], d_in_session, d_bars_all;
static int said_after_ba;
/* the sequence numbers seen lately, by TID (not through a window): a
   retried frame whose number is among the last 64 is a copy, dropped */
static struct { int base; uint64_t seen; } hist[17];
static unsigned stalls, stalls_addba;
static long long stall_us, last_data_t, last_gap, last_addba_t;
static int last_seq_tid[17] = { -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1 };
static void rx_bar(const uint8_t * f, int len);
static unsigned tx_retries, tx_retried;

void sta_rx(const uint8_t * f, int len, int rssi)
{
  int type, sub;
  if (len < 24) return;
  if (scan_ch >= 1 && scan_ch <= STA_NCHAN) ch_frames[scan_ch]++;
  rx_frames++;
  type = f[0] & 0x0c;
  sub = f[0] & 0xf0;
  if (type == 0x08) rx_data(f, len, rssi);
  else if (type == 0x04) { if (f[0] == 0x84) rx_bar(f, len); return; }   /* (a block ack request) */
  else if (type != 0) return;
  else if (sub == 0x80 || sub == 0x50) {
    if (scan_ch >= 1 && scan_ch <= STA_NCHAN) ch_beacons[scan_ch]++;
    rx_beacon(f, len, rssi);
    if (sub == 0x50 && lk.state != L_IDLE && !memcmp(f + 16, lk.b.bssid, 6)) lk.got_probe = 1;
  } else {
    rx_mgmt++;
    rx_join_mgmt(f, len);
  }
}

/* ---- transmitting: the rates ---- */

static int data_rate = STA_RATE_24M, ok_run, fail_run, tx_said;
static uint16_t seqno;

/* the network's rates: whether it has rate r */
static int has_rate(int r)
{
  int j;
  if (!lk.b.nrates) return r == STA_RATE_1M;
  for (j = 0; j < lk.b.nrates; j++) if ((lk.b.rates[j] & 0x7f) == sta_rates[r].unit) return 1;
  return 0;
}

/* the next rate below r the network has (1 Mb/s at least) */
static int lower_rate(int r)
{
  while (--r > STA_RATE_1M) if (has_rate(r)) return r;
  return STA_RATE_1M;
}

/* the highest rate up to r the network has */
static int rate_upto(int r)
{
  for (; r > STA_RATE_1M; r--) if (has_rate(r)) return r;
  return STA_RATE_1M;
}

/* the lowest rate the network says basic (its management frames'), 1
   Mb/s without one */
static int mgmt_rate(void)
{
  int r, j;
  for (r = 0; r < STA_NRATES; r++)
    for (j = 0; j < lk.b.nrates; j++)
      if ((lk.b.rates[j] & 0x80) && (lk.b.rates[j] & 0x7f) == sta_rates[r].unit) return r;
  return STA_RATE_1M;
}

static const char * rate_name(int r)
{
  static char s[2][24];
  static int k;
  k ^= 1;
  snprintf(s[k], sizeof s[k], "%d.%d Mb/s", sta_rates[r].kbps / 1000, sta_rates[r].kbps % 1000 / 100);
  return s[k];
}

/* the time an ACK takes at the lowest rate of the rate's kind, SIFS
   included (mac80211's ieee80211_generic_frame_duration, a long
   preamble, as ath5kd's): OFDM 16 us of SIFS, 20 of preamble and
   SIGNAL, 4 us symbols; CCK 10 us of SIFS, 192 of preamble and header */
static uint16_t ack_duration(int rate)
{
  int bits = 8 * 14;
  if (sta_rates[rate].cck) return (uint16_t)(10 + 192 + bits);
  return (uint16_t)(16 + 16 + 4 + 4 * ((16 + bits + 6 + 23) / 24));
}

/* a frame to the driver: its sequence number (ours to give) and
   duration filled */
static int tx_frame(uint8_t * wh, int hdrlen, const uint8_t * body, int blen, int kind, int rate)
{
  uint16_t dur;
  if ((wh[0] & 0x0c) != 0x04) {
    wh[22] = (uint8_t)(seqno << 4);
    wh[23] = (uint8_t)(seqno >> 4);
    seqno = (uint16_t)((seqno + 1) & 0xfff);
  }
  dur = (wh[4] & 1) ? 0 : ack_duration(rate);
  wh[2] = (uint8_t)dur;
  wh[3] = (uint8_t)(dur >> 8);
  if (R->tx(wh, hdrlen, body, blen, kind, rate) < 0) { tx_unqueued++; return -1; }
  return 0;
}

void sta_tx_status(int kind, uint8_t fc0, int rate, int ok, int retries)
{
  static const char * subs[16] = { "association request", 0, 0, 0, "probe request", 0, 0, 0, 0, 0,
                                   "disassociation", "authentication", "deauthentication" };
  if (rate < 0 || rate >= STA_NRATES) rate = 0;
  if (ok) tx_ok++;
  else tx_fail++;
  if (retries > 0) { tx_retried++; tx_retries += (unsigned)retries; }
  if (kind == STA_TX_LOGGED || (!ok && tx_said < 10)) {
    char r[24] = "";
    if (!ok && kind != STA_TX_LOGGED) tx_said++;
    if (retries >= 0) snprintf(r, sizeof r, ", %d retries", retries);
    (kind == STA_TX_LOGGED ? sta_say : sta_note)("TX: %s at %s %s%s",
         (fc0 & 0x0c) == 0x08 ? (kind ? "an EAPOL frame" : "a data frame") :
         subs[fc0 >> 4] ? subs[fc0 >> 4] : "a management frame", rate_name(rate),
         ok ? "acknowledged" : "not acknowledged", r);
  }
  if (kind != STA_TX_DATA) return;
  if (ok) {
    fail_run = 0;
    if (++ok_run >= 20) {
      int k;
      ok_run = 0;
      for (k = data_rate + 1; k < STA_NRATES; k++) if (has_rate(k)) { data_rate = k; break; }
    }
  } else {
    ok_run = 0;
    if (++fail_run >= 2 && data_rate > STA_RATE_1M) {
      fail_run = 0;
      data_rate = lower_rate(data_rate);
    }
  }
}

/* ---- the scan ---- */

#define DWELL_MS 200

static int scans;
static char env_ssid[33], env_pass[65];

static int radio_blocked(void)
{
  int i;
  if (!R->radio_blocked) return 0;
  for (i = 0; i < 3; i++) {                     /* (three readings, 10 ms apart: blocked if each says so) */
    if (R->radio_blocked() != 1) return 0;
    if (i < 2) mynos_sleep(10000);
  }
  return 1;
}

/* a passive scan of channels 1 to 13, DWELL_MS each: nothing sent; the
   radio idle after it. The networks said by channel, signal and
   security, not by name nor address (wifi.env's marked). -1 if the
   radio failed, -2 if its switch blocks it */
static int scan(void)
{
  int i, j, n = 0, frames = 0, beacons = 0;
  char extra[160];
  long long t0 = now_us();
  pthread_mutex_lock(&qlock);
  nbss = 0;
  scanned_at = now_us();
  pthread_mutex_unlock(&qlock);
  memset(ch_frames, 0, sizeof ch_frames);
  memset(ch_beacons, 0, sizeof ch_beacons);
  for (i = 1; i <= STA_NCHAN; i++) {
    long long end;
    scan_ch = i;
    if (R->tune(i, i == 1) < 0) { R->stop(); scans++; say("scan %d: channel %d failed: stopped", scans, i); return -1; }
    if (i == 1 && radio_blocked()) {
      R->stop();
      scans++;
      say("scan %d: not done, the radio is off (the Wi-Fi key, its RF kill switch)", scans);
      return -2;
    }
    end = now_us() + DWELL_MS * 1000LL;
    while (now_us() < end) {
      R->poll();
      mynos_sleep(2000);
    }
    R->poll();
    extra[0] = 0;
    if (R->scan_channel_done) R->scan_channel_done(i, extra, sizeof extra);
    pthread_mutex_lock(&qlock);
    for (j = 0, n = 0; j < nbss; j++) n += bsses[j].channel == i;
    pthread_mutex_unlock(&qlock);
    frames += ch_frames[i];
    beacons += ch_beacons[i];
    say("scan %d: channel %2d (%d MHz): %d frames, %d beacons, %d networks%s%s", scans + 1, i, 2407 + 5 * i,
        ch_frames[i], ch_beacons[i], n, extra[0] ? ", " : "", extra);
  }
  R->stop();
  scans++;
  n = 0;
  pthread_mutex_lock(&qlock);
  for (i = 0; i < nbss; i++) {                  /* (other people's networks: no name, no address) */
    struct bss * x = &bsses[i];
    say("  network %d: channel %2d, %4d dBm, %-14s %d beacons%s%s%s", i + 1, x->channel, x->rssi, x->sec, x->beacons,
        x->ht ? ", HT" : "", x->ssid[0] ? "" : ", hidden",
        env_ssid[0] && !strcmp(x->ssid, env_ssid) ? " (wifi.env's network)" : "");
    n++;
  }
  pthread_mutex_unlock(&qlock);
  say("scan %d: %d networks in %lld ms (%d frames, %d beacons)", scans, n, (now_us() - t0) / 1000, frames, beacons);
  return 0;
}

/* ---- joining ---- */

static void hdr80211(uint8_t * h, uint8_t fc0, uint8_t fc1, const uint8_t * a1, const uint8_t * a3)
{
  memset(h, 0, 24);
  h[0] = fc0;
  h[1] = fc1;
  memcpy(h + 4, a1, 6);
  memcpy(h + 10, sta_mac, 6);
  memcpy(h + 16, a3, 6);
}

/* our rates as the network's, its basic ones marked: the supported
   rates' element and the extended one's */
static int rate_elements(uint8_t * b)
{
  uint8_t r[12];
  int i, n = 0, nr = 0;
  static const uint8_t order[12] = { 2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108 };
  for (i = 0; i < 12; i++) {
    int j, basic = 0;
    for (j = 0; j < lk.b.nrates; j++) if ((lk.b.rates[j] & 0x7f) == order[i]) basic = lk.b.rates[j] & 0x80;
    r[nr++] = (uint8_t)(order[i] | basic);
  }
  b[n++] = 1; b[n++] = 8;
  memcpy(b + n, r, 8); n += 8;
  b[n++] = 50; b[n++] = (uint8_t)(nr - 8);
  memcpy(b + n, r + 8, (size_t)(nr - 8)); n += nr - 8;
  return n;
}

/* a probe request for the network's name, to its access point */
static int send_probe(void)
{
  uint8_t h[24], b[112];
  int n = 0, l = (int)strlen(lk.ssid);
  hdr80211(h, 0x40, 0, lk.b.bssid, lk.b.bssid);
  b[n++] = 0; b[n++] = (uint8_t)l;
  memcpy(b + n, lk.ssid, (size_t)l); n += l;
  n += rate_elements(b + n);
  if (ht_on) { memcpy(b + n, ht_elem, (size_t)ht_len); n += ht_len; }
  return tx_frame(h, 24, b, n, STA_TX_PROBE, mgmt_rate());
}

static int send_auth(void)
{
  uint8_t h[24], b[6] = { 0, 0, 1, 0, 0, 0 };   /* open system, sequence 1, status 0 */
  hdr80211(h, 0xb0, 0, lk.b.bssid, lk.b.bssid);
  return tx_frame(h, 24, b, 6, STA_TX_LOGGED, mgmt_rate());
}

static int send_assoc(void)
{
  uint8_t h[24], b[256];
  int n = 0, rl = 0;
  uint16_t cap = 0x0001;                       /* ESS */
  const unsigned char * rsn = lk.rsn ? wpa_ie(&rl) : NULL;
  if (lk.b.cap & 0x10) cap |= 0x0010;          /* privacy */
  if (lk.b.cap & 0x400) cap |= 0x0400;         /* short slot */
  hdr80211(h, 0x00, 0, lk.b.bssid, lk.b.bssid);
  b[n++] = (uint8_t)cap; b[n++] = (uint8_t)(cap >> 8);
  b[n++] = 10; b[n++] = 0;                     /* listen interval */
  b[n++] = 0; b[n++] = (uint8_t)strlen(lk.ssid);
  memcpy(b + n, lk.ssid, strlen(lk.ssid)); n += (int)strlen(lk.ssid);
  n += rate_elements(b + n);
  if (rsn && rl > 0 && n + rl < (int)sizeof b - 16) { memcpy(b + n, rsn, (size_t)rl); n += rl; }
  if (ht_on && n + ht_len < (int)sizeof b - 16) { memcpy(b + n, ht_elem, (size_t)ht_len); n += ht_len; }
  if (lk.b.wmm && ht_on) {                     /* WMM's information element, QoS info 0: an HT station is a QoS one
                                                   (a legacy link stays as the first rounds': no WMM, plain data) */
    static const uint8_t wmm[] = { 221, 7, 0x00, 0x50, 0xf2, 2, 0, 1, 0 };
    memcpy(b + n, wmm, sizeof wmm); n += (int)sizeof wmm;
  }
  return tx_frame(h, 24, b, n, STA_TX_LOGGED, mgmt_rate());
}

static void send_deauth(int reason)
{
  uint8_t h[24], b[2] = { (uint8_t)reason, 0 };
  hdr80211(h, 0xc0, 0, lk.b.bssid, lk.b.bssid);
  tx_frame(h, 24, b, 2, STA_TX_LOGGED, mgmt_rate());
}

static void ro_off(int tid, int deliver_held);

/* an ADDBA request: accepted if this link takes block acks (the chip
   told first: its block acks), its window from its starting sequence
   number, our buffer 64 frames at most; else declined, status 37 (the
   access point sends single frames). The answer: its dialog token, the
   parameters (immediate, its TID, our buffer), its timeout */
static void addba_request(const uint8_t * f)
{
  uint8_t h[24], b[9];
  int params = f[27] | f[28] << 8, tid = (params >> 2) & 15, size = params >> 6, ssn = (f[31] | f[32] << 8) >> 4;
  int accept = ba_ok && tid < 8 && R->ba;
  last_addba_t = now_us();
  if (!size || size > BA_WIN) size = BA_WIN;
  hdr80211(h, 0xd0, 0, lk.b.bssid, lk.b.bssid);
  b[0] = 3; b[1] = 1; b[2] = f[26];
  if (accept && !ro[tid].buf && !(ro[tid].buf = malloc(BA_WIN * BA_FRAME))) accept = 0;
  if (accept) {
    struct reord * r = &ro[tid];
    int rp = (params & 0x3c) | 0x02 | size << 6;          /* (immediate, its TID, our buffer; no A-MSDU in an A-MPDU) */
    if (r->on) ro_off(tid, 1);
    memset(r->have, 0, sizeof r->have);
    r->held = 0;
    r->head = ssn;
    r->size = size;
    r->on = 1;
    R->ba(lk.b.bssid, lk.aid, tid, 1);
    said_after_ba = 1;
    b[3] = 0; b[4] = 0;
    b[5] = (uint8_t)rp; b[6] = (uint8_t)(rp >> 8);
    if (ba_accepted++ < 3)
      say("HT: a block ack session for TID %d accepted (its buffer %d, ours %d, from sequence %d, timeout %u TU)", tid, params >> 6, size, ssn,
          f[29] | f[30] << 8);
  } else {
    b[3] = 37; b[4] = 0;
    b[5] = f[27]; b[6] = f[28];
    if (ba_declined++ < 3)
      say("HT: the access point asked for a block ack session (TID %d): declined (no A-MPDU here)", tid);
  }
  b[7] = f[29]; b[8] = f[30];
  tx_frame(h, 24, b, 9, ba_accepted + ba_declined <= 3 ? STA_TX_LOGGED : STA_TX_PROBE, mgmt_rate());
}

/* a DELBA: the session of its TID ended, what its window held given */
static void delba(const uint8_t * f)
{
  int tid = f[27] >> 4;
  if (tid >= 8 || !ro[tid].on) return;
  if (ba_ended++ < 3) say("HT: the access point ended the block ack session of TID %d (reason %d)", tid, f[28] | f[29] << 8);
  ro_off(tid, 1);
}

/* the AP's answers while joining; its deauthentication or disassociation */
static void rx_join_mgmt(const uint8_t * f, int len)
{
  int sub = f[0] & 0xf0;
  if (lk.state == L_IDLE || memcmp(f + 10, lk.b.bssid, 6) || memcmp(f + 4, sta_mac, 6)) return;
  if (sub == 0xb0 && len >= 30) {               /* authentication: algorithm, sequence, status */
    if ((f[26] | f[27] << 8) == 2) { lk.auth_status = f[28] | f[29] << 8; lk.got_auth = 1; }
  } else if ((sub == 0x10 || sub == 0x30) && len >= 30) {   /* (re)association response */
    lk.assoc_status = f[26] | f[27] << 8;
    lk.aid = (uint16_t)((f[28] | f[29] << 8) & 0x3fff);
    lk.got_assoc = 1;
  } else if (sub == 0xd0 && len >= 26 && !(f[1] & 0x40) && f[24] == 3 && lk.state >= L_ASSOC) {
    if (f[25] == 0 && len >= 33) addba_request(f);          /* (block ack, category 3: ADDBA request) */
    else if (f[25] == 2 && len >= 30) delba(f);              /* (DELBA) */
  } else if ((sub == 0xc0 || sub == 0xa0) && len >= 26) {    /* deauthentication, disassociation */
    int why = f[24] | f[25] << 8;
    say("%s by the access point (reason %d)", sub == 0xc0 ? "deauthenticated" : "disassociated", why);
    lk.lost = why ? why : -1;
  }
}

/* ---- data frames, Ethernet's to 802.11's and back ---- */

#define QLEN   64
#define QFRAME 1600
struct fq { unsigned char d[QLEN][QFRAME]; int len[QLEN], head, n; };
static struct fq rxq, txq_eth;
static pthread_cond_t rx_ready = PTHREAD_COND_INITIALIZER;
static int rx_attached;

static int fq_put(struct fq * q, const unsigned char * d, int n)
{
  int i;
  if (q->n == QLEN || n > QFRAME) return -1;
  i = (q->head + q->n) % QLEN;
  memcpy(q->d[i], d, (size_t)n);
  q->len[i] = n;
  q->n++;
  return 0;
}

static int fq_get(struct fq * q, unsigned char * d)
{
  int n;
  if (!q->n) return -1;
  n = q->len[q->head];
  memcpy(d, q->d[q->head], (size_t)n);
  q->head = (q->head + 1) % QLEN;
  q->n--;
  return n;
}

/* an Ethernet frame (ours) to the AP: LLC/SNAP, CCMP (the host's) once
   the PTK is known (EAPOL's first replies before it); kind
   STA_TX_LOGGED: EAPOL, logged */
static int send_eth(const uint8_t * eth, int n, int kind)
{
  uint8_t h[26], body[QFRAME + 16], out[QFRAME + 32];
  int bl, hl = 24;
  if (n < 14 || n > QFRAME) return -1;
  hdr80211(h, 0x08, 0x01, lk.b.bssid, eth);     /* ToDS: A1 the AP, A2 us, A3 the destination */
  if (ht_on) {                                  /* an HT link's: QoS data, TID 0, a normal ack (mac80211 sends a QoS AP QoS data) */
    h[0] = 0x88;
    h[24] = 0;
    h[25] = 0;
    hl = 26;
  }
  memcpy(body, "\xaa\xaa\x03\x00\x00\x00", 6);
  memcpy(body + 6, eth + 12, (size_t)(n - 12));
  bl = 6 + n - 12;
  if (!lk.have_ptk) return tx_frame(h, hl, body, bl, kind, mgmt_rate());
  h[1] |= 0x40;                                /* protected */
  bl = ccmp_encrypt(lk.tk, ++lk.tx_pn, 0, h, hl, body, bl, out);
  if (bl < 0) return -1;
  return tx_frame(h, hl, out, bl, kind, kind ? mgmt_rate() : data_rate);
}

static void eapol(const uint8_t * eth, int n)
{
  unsigned char reply[300];
  int rl = 0, r;
  struct wpa_keys k;
  if (!lk.rsn) return;
  memset(&k, 0, sizeof k);
  r = wpa_eapol(eth, n, reply, &rl, &k);
  if (r) say("WPA2: an EAPOL-Key message from the access point%s", r & WPA_REPLY ? ", answered" : "");
  else say("WPA2: an EAPOL frame from the access point, not taken (wpa.c said why)");
  if (r & WPA_REPLY) send_eth(reply, rl, STA_TX_LOGGED);
  if (r & WPA_PTK) { memcpy(lk.tk, k.tk, 16); lk.have_ptk = 1; lk.tx_pn = 0; say("WPA2: the pairwise key (CCMP, on the host)"); }
  if (r & WPA_GTK) {
    if (k.gtk_len != 16) say("WPA2: a group key of %d bytes (not CCMP): broadcasts lost", k.gtk_len);
    else { memcpy(lk.gtk, k.gtk, 16); lk.gtk_idx = k.gtk_idx; lk.have_gtk = 1; say("WPA2: the group key (index %d)", k.gtk_idx); }
  }
  memset(&k, 0, sizeof k);
}

static int data_said, data_in;

/* a data frame from the AP: decrypted, to Ethernet, to netd (EAPOL to wpa.c) */
/* an MSDU (its LLC/SNAP header first) to Ethernet's, to netd (EAPOL to
   wpa.c) */
static unsigned rx_qfull;

static void deliver(const uint8_t * da, const uint8_t * sa, const uint8_t * body, int bl)
{
  static uint8_t eth[QFRAME + 32];
  int type;
  if (bl < 8 || body[0] != 0xaa || body[1] != 0xaa || body[2] != 0x03) { d_llc++; rx_dropped++; return; }
  type = body[6] << 8 | body[7];
  if (bl - 8 + 14 > (int)sizeof eth) { d_long++; rx_dropped++; return; }
  memcpy(eth, da, 6);
  memcpy(eth + 6, sa, 6);
  eth[12] = (uint8_t)(type >> 8); eth[13] = (uint8_t)type;
  memcpy(eth + 14, body + 8, (size_t)(bl - 8));
  if (type == 0x888e) { eapol(eth, bl - 8 + 14); return; }
  if (lk.state != L_RUN) return;
  if (!data_in++) say("the first data frame from the network, to netd");
  rx_tonetd++;
  pthread_mutex_lock(&qlock);
  if (rx_attached) {
    if (fq_put(&rxq, eth, bl - 8 + 14) == 0) pthread_cond_signal(&rx_ready);
    else rx_qfull++;
  }
  pthread_mutex_unlock(&qlock);
}

/* an MSDU, or an A-MSDU taken apart (each subframe its own DA, SA and
   length, padded to 4 bytes: an HT station must take them) */
static void msdu_out(const uint8_t * da, const uint8_t * sa, const uint8_t * body, int bl, int amsdu)
{
  int at = 0, n = 0;
  if (!amsdu) { deliver(da, sa, body, bl); return; }
  rx_amsdu++;
  while (at + 14 <= bl) {
    int l = body[at + 12] << 8 | body[at + 13];
    if (at + 14 + l > bl) { rx_amsdu_bad++; break; }
    deliver(body + at, body + at + 6, body + at + 14, l);
    n++;
    at += 14 + l;
    at = (at + 3) & ~3;
  }
  rx_amsdu_subs += (unsigned)n;
}

/* ---- the reordering windows (mac80211's ieee80211_sta_manage_reorder_buf,
   in short) ---- */

static void ro_release(struct reord * r, int s)
{
  msdu_out(r->da[s], r->sa[s], r->buf + (size_t)s * BA_FRAME, r->len[s], r->amsdu[s]);
  r->have[s] = 0;
  r->held--;
}

/* the frames from the window's head on that came, given in order */
static void ro_inorder(struct reord * r)
{
  while (r->have[r->head % BA_WIN]) {
    ro_release(r, r->head % BA_WIN);
    r->head = (r->head + 1) & 0xfff;
  }
}

/* the window's head moved on to sequence number to: what it held before
   given in order, the holes given up */
static void ro_advance(struct reord * r, int to)
{
  int d = (to - r->head) & 0xfff, k;
  if (d >= 2048) return;                        /* (behind: nothing to do) */
  if (d > BA_WIN) d = BA_WIN;                   /* (past all it may hold: each slot looked at once) */
  for (k = 0; k < d; k++) {
    int s = (r->head + k) % BA_WIN;
    if (r->have[s]) ro_release(r, s);
    else if (r->held) ba_holes++;
  }
  r->head = to & 0xfff;
  ro_inorder(r);
}

static void ro_off(int tid, int give)
{
  struct reord * r = &ro[tid];
  int k;
  if (!r->on) return;
  for (k = 0; k < BA_WIN && r->held; k++) {
    int s = (r->head + k) % BA_WIN;
    if (r->have[s]) { if (give) ro_release(r, s); else { r->have[s] = 0; r->held--; } }
  }
  r->held = 0;
  r->on = 0;
  if (R->ba) R->ba(lk.b.bssid, lk.aid, tid, 0);
}

/* a frame of a session's TID: given if it is the window's next, held
   if it is ahead within it (the window moved if it is past its end),
   dropped if it is behind it (its copy already given) or held already */
static void ro_put(int tid, int seq, const uint8_t * da, const uint8_t * sa, const uint8_t * body, int bl, int amsdu)
{
  struct reord * r = &ro[tid];
  int d = (seq - r->head) & 0xfff, s;
  if (d >= 2048) { ba_old++; return; }
  if (d >= r->size) ro_advance(r, (seq - r->size + 1) & 0xfff);
  s = seq % BA_WIN;
  if (r->have[s]) { ba_dup++; return; }
  if (bl > BA_FRAME) { d_long++; rx_dropped++; return; }
  if (seq == r->head) {                         /* (the next: given at once) */
    ba_inorder++;
    msdu_out(da, sa, body, bl, amsdu);
    r->head = (r->head + 1) & 0xfff;
    ro_inorder(r);
    return;
  }
  ba_held++;
  memcpy(r->buf + (size_t)s * BA_FRAME, body, (size_t)bl);
  memcpy(r->da[s], da, 6);
  memcpy(r->sa[s], sa, 6);
  r->len[s] = bl;
  r->amsdu[s] = (uint8_t)amsdu;
  r->since[s] = now_us();
  r->have[s] = 1;
  r->held++;
}

/* a frame held 100 ms: the holes before it given up */
static void ro_tick(void)
{
  int t, k;
  long long now = now_us();
  for (t = 0; t < 8; t++) {
    struct reord * r = &ro[t];
    if (!r->on || !r->held) continue;
    for (k = 1; k < BA_WIN; k++) {
      int s = (r->head + k) % BA_WIN;
      if (!r->have[s]) continue;
      if (now - r->since[s] > 100000) { ba_late++; ro_advance(r, (r->head + k) & 0xfff); }
      break;
    }
  }
}

/* a BAR from the access point: its window's head to its starting
   sequence number (the chip answered it with a block ack) */
static void rx_bar(const uint8_t * f, int len)
{
  int ctl, tid;
  if (len < 20 || lk.state < L_ASSOC || memcmp(f + 4, sta_mac, 6) || memcmp(f + 10, lk.b.bssid, 6)) return;
  d_bars_all++;
  ctl = f[16] | f[17] << 8;
  tid = ctl >> 12;
  if (tid >= 8 || !ro[tid].on) return;
  ba_bars++;
  ro_advance(&ro[tid], (f[18] | f[19] << 8) >> 4);
}

/* whether seq was seen lately on this TID (and now it is); a first try
   far behind (the access point's numbers started again) starts the
   history again */
static int seen_lately(int tid, int seq, int retried)
{
  int d = (seq - hist[tid].base) & 0xfff;
  if (d < 64) {
    if (hist[tid].seen >> d & 1) return 1;
    hist[tid].seen |= 1ULL << d;
    return 0;
  }
  if (d < 2048) {                               /* ahead: the history moved so seq is its last */
    int shift = d - 63;
    hist[tid].seen = shift >= 64 ? 0 : hist[tid].seen >> shift;
    hist[tid].base = (hist[tid].base + shift) & 0xfff;
    hist[tid].seen |= 1ULL << 63;
    return 0;
  }
  if (retried) return 1;                        /* (behind it: older than 64 numbers, a copy) */
  hist[tid].base = (seq - 63) & 0xfff;
  hist[tid].seen = 1ULL << 63;
  return 0;
}

/* a data frame from the AP: decrypted, to Ethernet, to netd; a session's
   TID through its window */
static void rx_data(const uint8_t * f, int len, int rssi)
{
  static uint8_t plain[4096];
  int qos = (f[0] & 0x80) != 0, hl = 24 + (qos ? 2 : 0), bl, amsdu = qos && (f[24] & 0x80);
  int tid = qos ? f[24] & 15 : 16, unicast = !(f[4] & 1), seq = (f[22] | f[23] << 8) >> 4, ba = 0;
  const uint8_t * body;
  long long t;
  if (lk.state < L_ASSOC || !lk.got_assoc || (f[1] & 3) != 2 || memcmp(f + 10, lk.b.bssid, 6)) return;
  if (f[0] & 0x40) return;                     /* (no data: a null frame) */
  if (!unicast && !memcmp(f + 16, sta_mac, 6)) return;   /* (our own broadcast, sent back) */
  if (unicast) {
    if (memcmp(f + 4, sta_mac, 6)) return;
    ba = tid < 8 && ro[tid].on;
    t = now_us();                               /* (the link's pauses) */
    if (last_data_t && t - last_data_t > 100000 && t - last_data_t < 3000000 && last_gap <= 20000) {
      stalls++;
      stall_us += t - last_data_t;
      if (last_addba_t >= last_data_t - 50000 && last_addba_t <= t) stalls_addba++;
    }
    if (last_data_t) last_gap = t - last_data_t;
    last_data_t = t;
    if (f[1] & 0x08) d_retrybit++;
    d_by_tid[tid]++;
    if (ba) d_in_session++;
    if (said_after_ba && said_after_ba < 4) {
      said_after_ba++;
      say("HT: a data frame after the session began: %s, TID %d, QoS control %02x%02x, sequence %d, %s%s", qos ? "QoS" : "not QoS",
          tid & 15, qos ? f[25] : 0, qos ? f[24] : 0, seq, f[1] & 0x08 ? "retried" : "first try",
          ba ? ", through its window" : ", not through a window (its TID has no session)");
    }
    if (last_seq_tid[tid] >= 0) {
      int d = (seq - last_seq_tid[tid]) & 0xfff;
      if (d > 1 && d < 256) d_gaps += (unsigned)(d - 1);
      if (d < 2048) last_seq_tid[tid] = seq;
    } else {
      last_seq_tid[tid] = seq;
      hist[tid].base = (seq - 63) & 0xfff;
      hist[tid].seen = 0;
    }
    if (!ba && seen_lately(tid, seq, f[1] & 0x08) && (f[1] & 0x08)) { d_copies++; return; }   /* a copy: dropped (a window drops its own) */
  }
  if (qos && (f[1] & 0x80)) hl += 4;           /* (an HT control field) */
  if (len < hl + 8) { d_short++; rx_dropped++; return; }
  if (rssi > -256) lk.rssi = rssi;
  body = f + hl;
  bl = len - hl;
  if (f[1] & 0x40) {                           /* protected: the pairwise key, or the group's */
    int group = !unicast;
    const uint8_t * key = group ? lk.gtk : lk.tk;
    if (group ? !lk.have_gtk : !lk.have_ptk) { d_nokey++; rx_dropped++; return; }
    bl = ccmp_decrypt(key, f, hl, body, bl, plain, NULL, NULL);
    if (bl < 0) {
      rx_undecrypted++;
      if (data_said++ < 5) say("a %s frame not decrypted", group ? "group" : "unicast");
      return;
    }
    body = plain;
  } else if (lk.rsn && !(!amsdu && bl >= 8 && body[6] == 0x88 && body[7] == 0x8e)) {
    d_clear++;
    rx_dropped++;                              /* (unprotected on a WPA2 network: only EAPOL) */
    return;
  }
  if (ba) ro_put(tid, seq, f + 4, f + 16, body, bl, amsdu);
  else msdu_out(f + 4, f + 16, body, bl, amsdu);   /* DA: A1, SA: A3 */
}

/* ---- joining and leaving ---- */

/* the link left: a deauthentication first if asked (and associated);
   the BSSID cleared, the radio idle: nothing left sending */
static void leave(int deauth)
{
  if (lk.state == L_IDLE) return;
  if (deauth && lk.state >= L_ASSOC) {
    send_deauth(3);
    R->drain();
    say("left the network (a deauthentication sent)");
  }
  {
    int t;
    for (t = 0; t < 8; t++) ro_off(t, 0);       /* (the sessions ended with the link) */
  }
  R->bssid(NULL, 0);
  R->stop();
  pthread_mutex_lock(&qlock);
  lk.state = L_IDLE;
  lk.have_ptk = lk.have_gtk = 0;
  memset(lk.tk, 0, sizeof lk.tk);
  memset(lk.gtk, 0, sizeof lk.gtk);
  rxq.n = txq_eth.n = 0;
  pthread_mutex_unlock(&qlock);
}

/* wait (polling) for a flag, up to ms */
static int wait_flag(volatile int * flag, int ms)
{
  long long end = now_us() + ms * 1000LL;
  while (!*flag && !lk.lost && now_us() < end) {
    R->poll();
    mynos_sleep(1000);
  }
  return *flag ? 0 : -1;
}

/* the driver told a join's step (struct sta_radio's join_step) */
static void step(const char * what) { if (R->join_step) R->join_step(what); }

static void want(const char * why, char * err, int errlen) { snprintf(err, (size_t)errlen, "%s", why); say("join: %s", why); }

/* the network named, its strongest access point: 0 joined, or -1 and
   why (its name never logged) */
static int join(const char * ssid, const char * pass, char * err, int errlen)
{
  int i, k, found = -1, r;
  long long t0 = now_us();
  unsigned ok0, fail0;
  leave(1);
  for (k = 0; k < 2 && found < 0; k++) {
    if (k == 1 || !nbss || now_us() - scanned_at > SCAN_OLD_US) {
      r = scan();
      if (r == -2) { want("the radio is off (the Wi-Fi key, its RF kill switch)", err, errlen); return -1; }
      if (r < 0) { want("the scan failed", err, errlen); return -1; }
    }
    pthread_mutex_lock(&qlock);
    for (i = 0; i < nbss; i++)
      if (!strcmp(bsses[i].ssid, ssid) && bsses[i].channel >= 1 && bsses[i].channel <= STA_NCHAN &&
          (found < 0 || bsses[i].rssi > bsses[found].rssi)) found = i;
    if (found >= 0) lk.b = bsses[found];
    pthread_mutex_unlock(&qlock);
  }
  if (found < 0) { want("the network is not in range (no beacon of it in two scans)", err, errlen); return -1; }
  snprintf(lk.ssid, sizeof lk.ssid, "%s", ssid);
  lk.rsn = lk.b.secured == 2;
  if (lk.b.secured == 1) { want("the network is not WPA2 (WEP or WPA1): not supported", err, errlen); return -1; }
  if (lk.rsn && !lk.b.psk) { want("the network's WPA2 is not PSK (802.1X or SAE): not supported", err, errlen); return -1; }
  if (lk.rsn && !pass[0]) { want("the network needs a passphrase", err, errlen); return -1; }
  if (lk.rsn && lk.b.group != 4) { want("the network's group cipher is not CCMP (TKIP): not supported", err, errlen); return -1; }
  say("join: network %d, channel %d, %d dBm, %s%s%s, beacon %u TU, DTIM %u, %d rates (basic lowest %s)",
      found + 1, lk.b.channel, lk.b.rssi, lk.rsn ? "WPA2-PSK" : "open", lk.b.wmm ? ", WMM" : "",
      lk.b.ht ? ", HT" : "", lk.b.bintval, lk.b.dtim_period, lk.b.nrates, rate_name(mgmt_rate()));
  /* 802.11n: our HT element if the driver gives one and the access
     point is HT (not after it refused an association with it) */
  {
    int ba = 0;
    ht_len = R->ht_cap ? R->ht_cap(ht_elem, &ba) : 0;
    ht_on = lk.b.ht && lk.b.wmm && ht_len > 0 && !ht_refused;   /* (HT needs QoS: no WMM, no HT) */
    ba_ok = ht_on && ba && R->ba;
  }
  last_data_t = last_gap = last_addba_t = 0;
  memset(last_seq_tid, 0xff, sizeof last_seq_tid);
  said_after_ba = 0;
  if (ht_on)
    say("join: HT: ours in the probe and association requests (MCS 0-7 received, 20 MHz, short GI), WMM's element too "
        "(a QoS station: QoS data sent, TID 0); block ack sessions %s, A-MSDUs taken; sent at legacy rates",
        ba_ok ? "accepted (A-MPDUs: the chip's block acks, our reordering window)" : "declined (single frames)");
  else
    say("join: HT not used (%s): legacy rates both ways", !lk.b.ht ? "the access point is not HT" :
        ht_len <= 0 ? "the driver's default, or its switch" : !lk.b.wmm ? "the access point has no WMM: HT needs QoS" :
        "the last association with HT failed: this one without");
  if (lk.rsn) wpa_start(ssid, pass, sta_mac, lk.b.group);
  lk.rssi = lk.b.rssi;
  lk.aid = 0;
  lk.lost = 0;
  lk.got_auth = lk.got_assoc = lk.got_probe = 0;
  data_rate = rate_upto(STA_RATE_24M);
  ok_run = fail_run = 0;
  ok0 = tx_ok;
  fail0 = tx_fail;
  /* the channel; the BSSID for the receive filter, beacons kept for the
     link's watch */
  scan_ch = lk.b.channel;
  step("start");
  if (R->tune(lk.b.channel, 1) < 0) {
    R->stop();
    want("the chip did not take the channel", err, errlen);
    return -1;
  }
  if (radio_blocked()) { R->stop(); want("the radio is off (the Wi-Fi key, its RF kill switch)", err, errlen); return -1; }
  R->bssid(lk.b.bssid, 0);
  pthread_mutex_lock(&qlock);
  lk.state = L_AUTH;
  lk.last_beacon = now_us();
  pthread_mutex_unlock(&qlock);
  say("join: on channel %d", lk.b.channel);
  step("on channel");
  for (i = 0, lk.got_probe = 0; i < 2 && !lk.got_probe; i++) {      /* (an active probe: the AP there) */
    if (send_probe() < 0) say("join: the probe request not queued");
    wait_flag(&lk.got_probe, 60);
  }
  say("join: probe %s (TX: %u acknowledged, %u not)", lk.got_probe ? "answered" : "not answered (going on: its beacons were heard)",
      tx_ok - ok0, tx_fail - fail0);
  step("probed");
  for (i = 0, lk.got_auth = 0; i < 4 && !lk.got_auth && !lk.lost; i++) {
    if (send_auth() < 0) say("join: the authentication not queued");
    wait_flag(&lk.got_auth, 300);
  }
  if (!lk.got_auth || lk.auth_status) {
    snprintf(err, (size_t)errlen, lk.got_auth ? "the access point refused the authentication (status %d)" :
             "no answer from the access point", lk.auth_status);
    say("join: %s (TX: %u acknowledged, %u not)", err, tx_ok - ok0, tx_fail - fail0);
    step("no authentication");
    if (R->say_health) R->say_health();
    leave(0);
    return -1;
  }
  say("join: authenticated (open system)");
  step("authenticated");
  lk.state = L_ASSOC;
  for (i = 0, lk.got_assoc = 0; i < 4 && !lk.got_assoc && !lk.lost; i++) {
    if (send_assoc() < 0) say("join: the association request not queued");
    wait_flag(&lk.got_assoc, 500);
  }
  if (!lk.got_assoc || lk.assoc_status) {
    step("no association");
    leave(1);
    snprintf(err, (size_t)errlen, lk.got_assoc ? "the access point refused the association (status %d)" :
             "no answer to the association", lk.assoc_status);
    say("join: %s%s", err, ht_on ? " (with HT: the next try without)" : "");
    if (ht_on) ht_refused = 1;
    return -1;
  }
  R->bssid(lk.b.bssid, lk.aid);
  say("join: associated (AID %u) in %lld ms", lk.aid, (now_us() - t0) / 1000);
  step("associated");
  lk.state = L_KEYS;
  if (lk.rsn) {
    long long end = now_us() + 8000000LL;
    while (!(lk.have_ptk && lk.have_gtk) && !lk.lost && now_us() < end) {
      R->poll();
      mynos_sleep(1000);
    }
    if (!(lk.have_ptk && lk.have_gtk)) {
      step("no keys");
      leave(1);
      want(lk.have_ptk ? "no group key from the access point" : "the WPA2 handshake failed (a wrong passphrase?)", err, errlen);
      return -1;
    }
    say("join: the keys installed (CCMP on the host, ccmp.c)");
    step("keys");
  }
  pthread_mutex_lock(&qlock);
  lk.state = L_RUN;
  lk.count++;
  lk.last_beacon = now_us();
  lk.up = now_us();
  pthread_mutex_unlock(&qlock);
  data_in = 0;
  say("join: connected in %lld ms: the link is up (netd's DHCP next)", (now_us() - t0) / 1000);
  return 0;
}

/* ---- wifi/1, as athd, ath5kd, iwmd and wifid serve it: "wifi" (0 the
   MAC address, 1 send a frame, 2 the status, 4 the signal, 8 on,
   asked), "wifirx" (3 the frames), "wifictl" (5 scan: the networks,
   each name once, its strongest; 6 join, remembered in
   /etc/secrets/wifi.env; 7 disconnect; 8 on or off). The main thread
   alone speaks to the chip: what is asked is handed to it under
   qlock. ---- */

enum { OP_NONE, OP_SCAN, OP_JOIN, OP_LEAVE, OP_ON, OP_OFF };
static pthread_cond_t op_cond = PTHREAD_COND_INITIALIZER, op_done = PTHREAD_COND_INITIALIZER;
static int op, op_result, ctl_port = -1, enabled = 1, dead;
static char op_ssid[33], op_pass[65], op_error[160];
static int want_join;
static long long next_join;

#define ENV_FILE "/etc/secrets/wifi.env"

static void read_env(void)
{
  FILE * f = fopen(ENV_FILE, "r");
  char line[160];
  if (!f) return;
  while (fgets(line, sizeof line, f)) {
    char * v = strchr(line, '=');
    size_t n;
    if (!v) continue;
    *v++ = 0;
    n = strlen(v);
    while (n && (v[n - 1] == '\n' || v[n - 1] == '\r')) v[--n] = 0;
    if (!strcmp(line, "SSID")) snprintf(env_ssid, sizeof env_ssid, "%s", v);
    else if (!strcmp(line, "PASSPHRASE")) snprintf(env_pass, sizeof env_pass, "%s", v);
    else if (!strcmp(line, "ENABLED")) enabled = strcmp(v, "0") != 0;
  }
  memset(line, 0, sizeof line);
  fclose(f);
}

static void write_env(void)
{
  FILE * f = fopen(ENV_FILE, "w");
  if (!f) { say(ENV_FILE " not written"); return; }
  fprintf(f, "SSID=%s\nPASSPHRASE=%s\n", env_ssid, env_pass);
  if (!enabled) fprintf(f, "ENABLED=0\n");
  fclose(f);
}

static void deadline(struct timespec * t, int ms)
{
  clock_gettime(CLOCK_REALTIME, t);
  t->tv_nsec += (long)ms % 1000 * 1000000L;
  t->tv_sec += ms / 1000 + t->tv_nsec / 1000000000L;
  t->tv_nsec %= 1000000000L;
}

/* an operation for the main thread, waited for (a minute at most) */
static int operate(int what, const char * ssid, const char * pass, char * err, int errlen)
{
  struct timespec t;
  int r;
  pthread_mutex_lock(&qlock);
  while (op != OP_NONE) pthread_cond_wait(&op_done, &qlock);
  op = what;
  snprintf(op_ssid, sizeof op_ssid, "%s", ssid ? ssid : "");
  snprintf(op_pass, sizeof op_pass, "%s", pass ? pass : "");
  op_error[0] = 0;
  pthread_cond_broadcast(&op_cond);
  deadline(&t, 60000);
  while (op == what && pthread_cond_timedwait(&op_done, &qlock, &t) == 0) ;
  if (op == what) { r = -1; snprintf(err, (size_t)errlen, "the Wi-Fi did not answer"); }
  else { r = op_result; snprintf(err, (size_t)errlen, "%s", op_error); }
  pthread_mutex_unlock(&qlock);
  return r;
}

static int valid_text(const char * s, unsigned int n, unsigned int lo, unsigned int hi, int ascii)
{
  unsigned int i;
  if (n < lo || n > hi) return 0;
  for (i = 0; i < n; i++) {
    unsigned char c = (unsigned char)s[i];
    if (c < 32 || c == 127 || (ascii && c > 126)) return 0;
  }
  return 1;
}

static void serve(wire_reader * r, wire_writer * w, int ctl)
{
  long long k = wire_get_int(r);
  char err[160];
  if (r->error) { wire_reply_error(w, "invalid: wifi speaks wifi/1"); return; }
  if (k == 0) {
    wire_reply_ok(w);
    wire_put_string(w, (const char *)sta_mac, 6);
  } else if (k == 1) {
    unsigned int n;
    const char * f = wire_get_string(r, &n);
    int e;
    if (r->error || n < 14 || n > QFRAME) { wire_reply_error(w, "invalid: a frame"); return; }
    pthread_mutex_lock(&qlock);
    e = lk.state == L_RUN ? fq_put(&txq_eth, (const unsigned char *)f, (int)n) : 0;
    pthread_cond_broadcast(&op_cond);
    pthread_mutex_unlock(&qlock);
    if (e) wire_reply_error(w, "busy: the queue is full");
    else wire_reply_ok(w);
  } else if (k == 2) {
    pthread_mutex_lock(&qlock);
    wire_reply_ok(w);
    wire_put_int(w, lk.state == L_RUN);
    wire_put_cstring(w, lk.state == L_RUN ? lk.ssid : "");
    pthread_mutex_unlock(&qlock);
  } else if (k == 4) {
    wire_reply_ok(w);
    wire_put_int(w, lk.state == L_RUN && lk.rssi > -256 ? lk.rssi : 0);
  } else if (k == 3) {
    static unsigned char out[16384], fr[QFRAME];
    struct timespec t;
    long long ms = wire_get_int(r);
    int used = 0, n;
    if (ms < 0 || ms > 10000) ms = 1000;
    deadline(&t, (int)ms);
    pthread_mutex_lock(&qlock);
    rx_attached = 1;
    while (!rxq.n && pthread_cond_timedwait(&rx_ready, &qlock, &t) == 0) ;
    while (rxq.n && used + 2 + rxq.len[rxq.head] <= (int)sizeof out) {
      n = fq_get(&rxq, fr);
      out[used] = (unsigned char)n; out[used + 1] = (unsigned char)(n >> 8);
      memcpy(out + used + 2, fr, (size_t)n);
      used += 2 + n;
    }
    pthread_mutex_unlock(&qlock);
    wire_reply_ok(w);
    wire_put_string(w, (const char *)out, (unsigned int)used);
  } else if (k == 8) {
    long long v = wire_get_int(r);
    if (r->error || (v != -1 && !ctl) || (v != -1 && v != 0 && v != 1)) { wire_reply_error(w, "invalid: 1 on, 0 off, -1 asked (on wifictl)"); return; }
    if (v != -1) operate(v ? OP_ON : OP_OFF, NULL, NULL, err, sizeof err);
    wire_reply_ok(w);
    wire_put_int(w, enabled);
  } else if (ctl && k == 5) {
    int i, j, n = 0;
    static int keep[MAX_BSS];
    if (operate(OP_SCAN, NULL, NULL, err, sizeof err) < 0) { wire_reply_error(w, err[0] ? err : "the scan failed"); return; }
    pthread_mutex_lock(&qlock);
    for (i = 0; i < nbss; i++) {               /* named ones, each name once: its strongest */
      if (!bsses[i].ssid[0]) continue;
      for (j = 0; j < n; j++) if (!strcmp(bsses[keep[j]].ssid, bsses[i].ssid)) break;
      if (j == n) keep[n++] = i;
      else if (bsses[i].rssi > bsses[keep[j]].rssi) keep[j] = i;
    }
    wire_reply_ok(w);
    wire_put_int(w, n);
    for (j = 0; j < n; j++) {
      wire_put_cstring(w, bsses[keep[j]].ssid);
      wire_put_int(w, bsses[keep[j]].channel);
      wire_put_int(w, bsses[keep[j]].rssi > -256 ? bsses[keep[j]].rssi : 0);
      wire_put_int(w, bsses[keep[j]].secured);
    }
    pthread_mutex_unlock(&qlock);
  } else if (ctl && k == 6) {
    unsigned int sn, pn;
    char ssid[33], pass[65];
    const char * sp = wire_get_string(r, &sn), * pp = wire_get_string(r, &pn);
    if (r->error || !valid_text(sp, sn, 1, 32, 0)) { wire_reply_error(w, "invalid: a network's name is 1 to 32 bytes"); return; }
    if (pn && !valid_text(pp, pn, 8, 63, 1)) { wire_reply_error(w, "invalid: a WPA2 passphrase is 8 to 63 characters"); return; }
    memcpy(ssid, sp, sn); ssid[sn] = 0;
    memcpy(pass, pp, pn); pass[pn] = 0;
    if (operate(OP_JOIN, ssid, pass, err, sizeof err) < 0) wire_reply_error(w, err);
    else wire_reply_ok(w);
    memset(pass, 0, sizeof pass);
  } else if (ctl && k == 7) {
    if (operate(OP_LEAVE, NULL, NULL, err, sizeof err) < 0) wire_reply_error(w, err);
    else wire_reply_ok(w);
  } else
    wire_reply_error(w, "invalid: wifi speaks wifi/1");
}

static void * listener(void * arg)
{
  int port = (int)(long)arg;
  for (;;) {
    mynos_msg_t * m;
    wire_reader r;
    wire_writer w;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    wire_reader_init(&r, m->start, m->size);
    wire_writer_init(&w);
    if (wire_check_protocol(&r, "wifi/1") != 0) wire_reply_error(&w, "invalid: wifi speaks wifi/1");
    else if (({ wire_reader k = r; long long n = wire_get_int(&k); n != 2 && n != 4 && n != 5; }) && !mynos_mayManage(ch))
      wire_reply_error(&w, "denied: the network is an administrator's to change");   /* (its state, a scan: anybody's) */
    else serve(&r, &w, port == ctl_port);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
  }
  return NULL;
}

static void start_services(void)
{
  pthread_t t;
  int p1 = mynos_registryRegister("wifi"), p2 = mynos_registryRegister("wifirx");
  ctl_port = mynos_registryRegister("wifictl");
  if (p1 < 0 || p2 < 0 || ctl_port < 0) { say("cannot register wifi, wifirx, wifictl (%d, %d, %d)", p1, p2, ctl_port); return; }
  pthread_create(&t, NULL, listener, (void *)(long)p1);
  pthread_create(&t, NULL, listener, (void *)(long)p2);
  pthread_create(&t, NULL, listener, (void *)(long)ctl_port);
  say("wifi/1 served: wifi, wifirx, wifictl");
}

/* the main thread's: what was asked, done */
static void do_asked(void)
{
  int what, r = 0;
  char ssid[33], pass[65], err[160] = "";
  pthread_mutex_lock(&qlock);
  what = op;
  memcpy(ssid, op_ssid, sizeof ssid);
  memcpy(pass, op_pass, sizeof pass);
  pthread_mutex_unlock(&qlock);
  if (what == OP_NONE) return;
  if ((what == OP_SCAN || what == OP_JOIN) && dead) { r = -1; snprintf(err, sizeof err, "the Wi-Fi card failed (/var/hwinfo's %s)", R->record); }
  else if ((what == OP_SCAN || what == OP_JOIN) && !enabled) { r = -1; snprintf(err, sizeof err, "the Wi-Fi is off (wifi on)"); }
  else if (what == OP_SCAN && lk.state != L_IDLE) {
    say("scan: connected, the networks as last heard (a scan would leave the network's channel)");
  } else if (what == OP_SCAN) {
    r = scan();
    if (r == -2) snprintf(err, sizeof err, "the radio is off: the Wi-Fi key (its RF kill switch) turned it off");
    else if (r < 0) { dead = 1; snprintf(err, sizeof err, "the scan failed (/var/hwinfo's %s)", R->record); }
  } else if (what == OP_ON) {
    if (!enabled) { enabled = 1; write_env(); want_join = env_ssid[0] != 0; next_join = 0; say("the Wi-Fi turned on"); }
  } else if (what == OP_OFF) {
    want_join = 0;
    leave(1);
    if (enabled) { enabled = 0; write_env(); say("the Wi-Fi turned off"); }
  } else if (what == OP_LEAVE) { want_join = 0; leave(1); }
  else {                                       /* join: remembered if it worked */
    want_join = 0;
    r = join(ssid, pass, err, sizeof err);
    if (r == 0) {
      want_join = 1;
      if (strcmp(env_ssid, ssid) || strcmp(env_pass, pass)) {
        snprintf(env_ssid, sizeof env_ssid, "%s", ssid);
        snprintf(env_pass, sizeof env_pass, "%s", pass);
        write_env();
      }
    }
  }
  memset(pass, 0, sizeof pass);
  pthread_mutex_lock(&qlock);
  memset(op_pass, 0, sizeof op_pass);
  op_result = r;
  snprintf(op_error, sizeof op_error, "%s", err);
  op = OP_NONE;
  pthread_cond_broadcast(&op_done);
  pthread_mutex_unlock(&qlock);
}

/* netd's frames, queued, to the AP */
static void send_queued(void)
{
  static unsigned char fr[QFRAME];
  int n;
  for (;;) {
    pthread_mutex_lock(&qlock);
    n = fq_get(&txq_eth, fr);
    pthread_mutex_unlock(&qlock);
    if (n < 0) break;
    if (lk.state == L_RUN) send_eth(fr, n, STA_TX_DATA);
  }
}

/* the link said each 10 s: its signal, the rate, what was sent and
   received in those 10 s; then the driver's health */
static void say_link(void)
{
  static long long next;
  if (now_us() < next) return;
  if (next) {
    say("link: %d dBm, channel %d, up %lld s; TX at %s: %u acknowledged, %u not (%u retried, %u retries), %u not queued; "
        "RX %u frames: %u data to netd, %u management, %u undecrypted, %u dropped",
        lk.rssi, lk.b.channel, (now_us() - lk.up) / 1000000, rate_name(data_rate), tx_ok, tx_fail, tx_retried, tx_retries,
        tx_unqueued, rx_frames, rx_tonetd, rx_mgmt, rx_undecrypted, rx_dropped);
    say("link: RX data: %u dropped (short %u, no key %u, clear %u, not LLC %u, long %u), %u with the retry bit (%u copies dropped), "
        "%u missing by their sequence numbers; %u pauses over 100 ms (%lld ms in all), %u of them within 50 ms of a block ack request",
        rx_dropped, d_short, d_nokey, d_clear, d_llc, d_long, d_retrybit, d_copies, d_gaps, stalls, stall_us / 1000, stalls_addba);
    if (rx_amsdu || ba_declined || ba_accepted || rx_qfull)
      say("link: RX %u A-MSDUs (%u subframes, %u cut short); block ack requests so far: %u declined, %u accepted, %u ended; %u frames lost: netd's queue full",
          rx_amsdu, rx_amsdu_subs, rx_amsdu_bad, ba_declined, ba_accepted, ba_ended, rx_qfull);
    say("link: RX unicast data by TID: 0 %u, 1 %u, 2 %u, 3 %u, 4 %u, 5 %u, 6 %u, 7 %u, not QoS %u; %u of a TID with a session; BARs %u",
        d_by_tid[0], d_by_tid[1], d_by_tid[2], d_by_tid[3], d_by_tid[4], d_by_tid[5], d_by_tid[6], d_by_tid[7], d_by_tid[16],
        d_in_session, d_bars_all);
    if (ba_ok)
      say("link: reordering: %u in order, %u held, %u behind the window, %u copies, %u holes given up (%u after 100 ms), %u BARs; sessions on: %s%s%s%s",
          ba_inorder, ba_held, ba_old, ba_dup, ba_holes, ba_late, ba_bars, ro[0].on ? "TID 0 " : "", ro[3].on ? "TID 3 " : "",
          ro[5].on || ro[6].on ? "TID 5/6 " : "", ro[0].on || ro[3].on || ro[5].on || ro[6].on ? "" : "none");
    if (R->say_health) R->say_health();
  }
  rx_amsdu = rx_amsdu_subs = rx_amsdu_bad = rx_qfull = 0;
  d_short = d_nokey = d_clear = d_llc = d_long = d_retrybit = d_copies = d_gaps = stalls = stalls_addba = 0;
  stall_us = 0;
  ba_inorder = ba_held = ba_old = ba_dup = ba_holes = ba_late = ba_bars = 0;
  memset(d_by_tid, 0, sizeof d_by_tid);
  d_in_session = d_bars_all = 0;
  tx_ok = tx_fail = tx_retried = tx_retries = tx_unqueued = 0;
  rx_frames = rx_tonetd = rx_mgmt = rx_undecrypted = rx_dropped = 0;
  next = now_us() + 10000000LL;
}

/* the link watched: its beacons (3 s without one: lost), the RF kill
   switch (each second), the AP's deauthentication; the link said */
static void watch_link(void)
{
  static long long next_rfkill;
  if (lk.state != L_RUN) return;
  if (now_us() - lk.last_beacon > 3000000LL) {
    say("the access point's beacons lost for 3 s: disconnected");
    lk.lost = -2;
  } else if (R->radio_blocked && now_us() >= next_rfkill) {
    next_rfkill = now_us() + 1000000LL;
    if (radio_blocked()) { say("the radio was switched off (the Wi-Fi key): disconnected"); lk.lost = -3; }
  }
  say_link();
}

int sta_run(const struct sta_radio * radio)
{
  int r;
  R = radio;
  read_env();
  say("the station: a passive scan of channels 1 to %d, %d ms each; legacy rates, CCMP on the host", STA_NCHAN, DWELL_MS);
  r = scan();
  if (r == -1) return -1;
  start_services();
  if (!enabled) say("the Wi-Fi is off (" ENV_FILE "'s ENABLED=0; wifi on)");
  else if (env_ssid[0]) { say("%s: a network to join%s", ENV_FILE, env_pass[0] ? ", with a passphrase" : ", open"); want_join = 1; }
  else say("no network to join (" ENV_FILE " has none: wifi connect NAME PASSPHRASE)");
  for (;;) {                                    /* (the link's frames, what is asked, the joins) */
    struct timespec t;
    if (lk.state != L_IDLE) {
      R->poll();
      send_queued();
      watch_link();
      ro_tick();
      if (R->tick) R->tick();
    }
    do_asked();
    if (lk.lost && lk.state != L_IDLE) {        /* (dropped by the AP, its beacons lost: joined again soon) */
      leave(0);
      lk.lost = 0;
      next_join = now_us() + 3000000LL;
    }
    if (want_join && enabled && !dead && lk.state == L_IDLE && now_us() >= next_join) {
      char err[160];
      if (join(env_ssid, env_pass, err, sizeof err) < 0) {
        next_join = now_us() + 20000000LL;
        say("join failed (%s): tried again in 20 s", err);
      }
    }
    pthread_mutex_lock(&qlock);                 /* (asleep till asked, or a frame to send: 2 ms at most joined) */
    if (op == OP_NONE && !txq_eth.n) {
      deadline(&t, lk.state != L_IDLE ? 2 : 20);
      pthread_cond_timedwait(&op_cond, &qlock, &t);
    }
    pthread_mutex_unlock(&qlock);
  }
  return 0;
}
