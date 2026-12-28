/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A soft MAC's station on the host (sta.c): what athd and ath5kd each
   do in their own file, written once for the drivers that come after
   them (rt2860d first; mynos-9a4o). The networks heard in a passive
   scan (their beacons), joining one (a probe request, open
   authentication, association with our RSN element, WPA2-PSK's 4-way
   handshake by wpa.c), its data frames to and from Ethernet's with CCMP
   on the host (../iwm/ccmp.c), wifi/1 served (wifi, wifirx, wifictl:
   netd's frames, the wifi command, the Wi-Fi window), the network in
   /etc/secrets/wifi.env joined and joined again, the link watched and
   said each 10 s. Legacy rates (1 to 54 Mb/s), management frames at the
   network's lowest basic rate, data from 24 Mb/s stepped down after two
   failures and up after twenty successes.

   The driver gives the radio (struct sta_radio): a channel, frames to
   the air, what it received (sta_rx) and what became of what it sent
   (sta_tx_status). One thread speaks to the chip: sta_run's, the
   driver's callbacks are called from it alone.

   The log's rules (athd's and ath5kd's): other people's networks are
   said by channel, signal and security, never by name or address; the
   network to join is marked, not named; our address is said by its
   maker's part (sta_masked); the passphrase never. */

#ifndef __STA_H__
#define __STA_H__

#include <stdint.h>

/* the legacy rates, slowest first (as ath5kd orders them): 500 kb/s
   units as 802.11's elements give them, kb/s, CCK or OFDM */
struct sta_rate {
  uint8_t unit;
  int kbps;
  int cck;
};
extern const struct sta_rate sta_rates[];
#define STA_NRATES 12
#define STA_RATE_1M 0
#define STA_RATE_24M 8

/* 2.4 GHz's channels 1 to 13 (the world's): scanned passively */
#define STA_NCHAN 13

/* what a frame given to the driver is: data (its status counted,
   the data rate stepped by it), management or EAPOL (its status
   logged), a probe request */
#define STA_TX_DATA 0
#define STA_TX_LOGGED 1
#define STA_TX_PROBE 2

/* the driver's radio. Each callback is called from sta_run's thread */
struct sta_radio {
  /* its record in /var/hwinfo ("rt2860.txt"), named in errors */
  const char * record;
  /* the radio onto channel ch (1 to 13), receiving every frame of the
     channel (beacons included); first: the first channel of a scan,
     or the network's when joining (a full reset, if the chip has a
     faster change): 0, or -1 (said by the driver) */
  int (*tune)(int ch, int first);
  /* the frames received and the transmit statuses read, given to
     sta_rx and sta_tx_status */
  void (*poll)(void);
  /* a frame to the air: its 802.11 header (hdrlen bytes: the duration
     and the sequence number filled), its body (the FCS the chip's); at
     the rate (an index in sta_rates), not acknowledged if its first
     address is a group's; kind: STA_TX_*. 0, or -1 (not queued) */
  int (*tx)(uint8_t * hdr, int hdrlen, const uint8_t * body, int blen, int kind, int rate);
  /* the frames given finished (sent, or given up), 100 ms at most */
  void (*drain)(void);
  /* the receive filter's BSSID: the access point's (NULL: none) and
     our association id (0 before it) */
  void (*bssid)(const uint8_t * bssid, int aid);
  /* nothing received or sent: the radio idle (after a scan, after
     leaving a network) */
  void (*stop)(void);
  /* the RF kill switch: 1 blocks the radio, 0 not, -1 no switch; NULL:
     none read */
  int (*radio_blocked)(void);
  /* after a channel's dwell in a scan: the driver's part of its line
     (its errors, its noise) into extra; NULL: none */
  void (*scan_channel_done)(int ch, char * extra, int n);
  /* the link's health each 10 s: the driver's lines (its counters);
     NULL: none */
  void (*say_health)(void);
  /* each turn of the main loop while on a network's channel (its
     calibrations, its watchdog); NULL: none */
  void (*tick)(void);
  /* 802.11n, asked at each join: our HT Capabilities element (its id
     and length first) into e, what the chip receives (its MCS, short GI,
     A-MSDU length): its length, or 0 to stay a legacy station (the
     driver's default, or its switch). With it, an HT access point's data
     comes at HT rates (QoS data, A-MSDUs taken apart here); *ba 1: its
     block ack sessions accepted (A-MPDUs, the chip's block acks through
     ba below, sta.c's reordering window), 0: declined. What we send
     stays at legacy rates. NULL: none */
  int (*ht_cap)(uint8_t * e, int * ba);
  /* a block ack session for TID tid from the access point ta (our AID
     aid) begun (on 1) or ended (0): the chip answers its A-MPDUs and
     BARs with block acks. NULL: sessions declined */
  void (*ba)(const uint8_t * ta, int aid, int tid, int on);
  /* a join's steps: "start" before its channel is set (the driver's
     switches read again there), then "on channel", "probed",
     "authenticated" or "no authentication", "associated" or "no
     association", "keys" or "no keys": the driver's state at each.
     NULL: none */
  void (*join_step)(const char * step);
};

/* the log: each line "NAME: ..." to the system log and into the record
   (/var/hwinfo/<processor>/RECORD, if that folder is there); a note
   into the record only. sta_log_open first, before any line */
void sta_log_open(const char * name, const char * record);
void sta_say(const char * fmt, ...) __attribute__((format(printf, 1, 2)));
void sta_note(const char * fmt, ...) __attribute__((format(printf, 1, 2)));
void sta_log_close(void);
/* an address as logged: its maker's part (the OUI), the rest hidden
   (four of them may be used in one line) */
const char * sta_masked(const uint8_t * a);
long long sta_now_us(void);

/* our MAC address: the driver's to set before sta_run */
extern uint8_t sta_mac[6];

/* from the driver's poll: a received frame, its 802.11 header first,
   without its FCS and the chip's padding; its signal in dBm (-256
   unknown); a frame the chip found bad is not given */
void sta_rx(const uint8_t * f, int len, int rssi);
/* from the driver's poll: what became of a frame given to tx: its kind
   and the first byte of its header, its rate (sta_rates' index), sent
   and acknowledged or not, its retries (-1 unknown) */
void sta_tx_status(int kind, uint8_t fc0, int rate, int ok, int retries);

/* the station: a first scan, wifi/1 served, /etc/secrets/wifi.env's
   network joined, what is asked done; it does not return. -1 if the
   first scan failed (the driver's lines said why) */
int sta_run(const struct sta_radio * radio);

#endif
