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
 * usbd's two halves (doc/decisions/usb.md, choice 8): the common part
 * (usbd.c: devices, hubs, keyboards and mice, usb/1) and a controller's
 * (xhci.c, dwc2.c, ehci.c, ohci.c, uhci.c), which it reaches through struct usb_hc only. An
 * endpoint is named by its address (0x81: IN 1); the common part's
 * buffers are ordinary memory, each controller copying through DMA
 * memory of its own. A transfer's end is told in xHCI's completion codes,
 * whatever the controller: 0 done (a short packet too), 6 stalled, 4 a
 * transaction's error, -1 no answer in time; others the controller's.
 */

#ifndef USBHC_H
#define USBHC_H

#include <mynos.h>
#include <mynos_usb.h>

#define PAGE 4096
#define BULK_MAX 65536                /* a bulk transfer's bytes, at most */
#define ISO_MAX 3072                  /* an isochronous packet's, at most (a high-speed
                                         endpoint's three transactions of 1024: a camera's) */

#define USB_DONE    0
#define USB_STALLED 6

struct usb_hc;

/* whether an endpoint's transfers go through bulk(), one at a time and
   waited for: a bulk one's, and an interrupt OUT one's (on the wire the
   same transaction; a device that is busy answers NAK to both). An
   interrupt IN one's are queued (intr) */
static inline int usb_waited(const unsigned char * ep)
{
  return (ep[3] & 3) == 2 || ((ep[3] & 3) == 3 && !(ep[2] & 0x80));
}

#define USB_SUPER(SPEED) ((SPEED) >= 4)

/* a device, on a root port or a hub's */
struct dev {
  struct usb_hc * hc;                 /* its controller */
  void * x;                           /* the controller's own (xHCI: slot, contexts, rings) */
  int port, speed;                    /* port: the root port; speed: 1 full, 2 low, 3 high, 4 super,
                                         5 and on super at 10 Gb/s and more (USB_SUPER: any of them) */
  unsigned int route;                 /* the hubs' ports below it, 4 bits each */
  int depth;                          /* the hubs above it */
  struct dev * tt_hub;                /* a LS/FS device's high-speed hub (NULL: none) */
  int tt_port;                        /* its port there */
  int hub_ports, ttt, power_ms;       /* a hub's ports, its TT's think time, its
                                         ports' time to power good */
  char loc[24];                       /* "5", "5.1", "2-5.1"...: for the log */
  int kind;                           /* 1 a keyboard, 2 a mouse, 9 a hub */
  int ep_addr, intr_len;              /* its interrupt IN endpoint, a report's bytes */
  unsigned char * report;             /* the last report read */
  unsigned char last[8];              /* a keyboard's last report */
  int pending;                        /* a transfer queued on it */
  int halted;                         /* its last transfer failed: its code */
  int errors;                         /* how many have */
  int hub_change;                     /* a hub's ports changed: its report */
  /* a mouse's reports, from its report descriptor (report protocol: the
     boot protocol's have no wheel); m_ok 0: the boot protocol's three
     bytes. Offsets in bits from the report's start (its id's byte
     included) */
  int m_ok, m_id, m_btn, m_nbtn, m_x, m_xs, m_y, m_ys, m_w, m_ws;
  int m_abs;                          /* its X absolute (a tablet's, a digitizer's) */
  /* a keyboard's pointer on another of its interfaces (a wireless
     keyboard's trackpad, on the same receiver): its endpoint (0 none),
     its report's bytes, its last report, its last transfer's failure */
  int ep2_addr, intr2_len, halted2;
  unsigned char * report2;
  struct dev * hub;                   /* the hub it is on (NULL: a root port) */
  int hub_port;                       /* its port there */
  int gone;                           /* unplugged (or never attached): its entry free */
  int fails;                          /* failed transfers in a row */
  /* for usb/1 (doc/decisions/usb.md) */
  int id;                             /* its number, never used again */
  int vendor, product, class;
  char name[64];                      /* its product string, or "" */
  unsigned char * cfg;                /* its configuration's descriptors */
  int cfg_len, config, configured;
  int own_iface;                      /* the interface usbd itself uses, or -1 */
  int own_iface2;                     /* and a keyboard's pointer's, or -1 */
  int holder[32];                     /* an interface's process, by its number; 0 none */
  int alt[32];                        /* an interface's alternate setting now */
  int nconfigs;                       /* its configurations (the device descriptor's) */
  int lent;                           /* the program the whole device is lent to, or 0 */
  int asked;                          /* a person is being asked whether to lend it */
};

/* an isochronous endpoint's packets, into a class driver's ring (IN),
   or from it (OUT: a USB speaker's) (choice 4) */
struct stream {
  int used, addr;                     /* its endpoint */
  int out;                            /* an OUT endpoint: the driver's packets sent */
  struct stream * fb;                 /* an OUT one's feedback endpoint (the device's
                                         clock), or NULL */
  struct stream * fb_of;              /* a feedback endpoint's OUT stream: its values
                                         into that one's ring header, no ring of its own */
  struct dev * d;
  int iface, interval;                /* interval: 2^n x 125 us */
  int max, nominal;                   /* a packet's bytes: at most, usually */
  int framed;                         /* packets kept: each with its length (usb/1's stream, packet -1) */
  void * x;                           /* the controller's own */
  mynos_msg_t * shm;                  /* the class driver's ring, once it streams */
  struct mynos_usb_ring_header * h;
  unsigned char * data;
  unsigned int size;                  /* (not read from h: the other side could change it) */
};

struct usb_hc {
  const char * name;
  int number;                         /* 1, 2...: before a device's place, but the first's */
  /* its events looked at: each transfer's end handed back (usb_intr_done,
     usb_iso_*); its root ports' changes kept for ports() */
  void (*events)(struct usb_hc * hc);
  /* its root ports: those with a device attached (usb_attach) the first
     time, then their changes (usb_root_device, usb_detach); main's only */
  void (*ports)(struct usb_hc * hc);
  /* a device made reachable, endpoint 0 at the size its speed starts
     with: 0, or -1 (said in the log) */
  int (*address)(struct dev * d);
  void (*ep0_size)(struct dev * d, int mps);   /* the size its descriptor says */
  void (*forget)(struct dev * d);              /* unplugged: its state freed */
  /* a request on endpoint 0: the data stage, IN into buf or OUT from it;
     the bytes that went, or -1 */
  int (*control)(struct dev * d, int type, int req, int value, int index, int length,
                 unsigned char * buf);
  /* an interrupt or bulk endpoint from its descriptor ([burst]: its
     SuperSpeed companion's), configured; drop: anew (its toggle from 0) */
  int (*open)(struct dev * d, const unsigned char * ep, int burst, int drop);
  void (*close)(struct dev * d, int addr);
  /* after a failed transfer [status]: the endpoint reset, its data toggle
     kept, unless the device stalled (which resets it there too) */
  void (*recover)(struct dev * d, int addr, int status);
  /* an interrupt IN transfer of len bytes queued: its end, later, through
     usb_intr_done */
  int (*intr)(struct dev * d, int addr, int len);
  /* a bulk (or interrupt OUT: usb_waited) transfer, waited for [limit] ms: the bytes that went, or -1
     (*why); the endpoint made new on both sides after a failure */
  int (*bulk)(struct dev * d, int addr, const unsigned char * ep, int burst,
              unsigned char * buf, int len, int limit, const char ** why);
  /* the endpoint made new on both sides (a class's reset) */
  int (*clear)(struct dev * d, const unsigned char * ep, int burst);
  /* an isochronous IN endpoint opened, its packets queued from start on,
     closed (gone: the device unplugged) */
  int (*iso_open)(struct stream * st, const unsigned char * ep, const char ** why);
  void (*iso_start)(struct stream * st);
  void (*iso_close)(struct stream * st, int gone);
  /* the machine's power-off (usb/1's off, init's, before S5): the
     controller stopped, its ports given back to the firmware; NULL:
     nothing to do. A BIOS's own code at S5 hung with EHCI still running
     (the Aspire One's, 2026-12-21; Linux's ehci_shutdown does as much) */
  void (*halt)(struct usb_hc * hc);
};

/* ---- the common part's, for the controllers ---- */

/* a device on a root port of hc, or a hub's port: attached */
void usb_attach(struct usb_hc * hc, int port, unsigned int route, int speed,
                struct dev * hub, int hub_port);
struct dev * usb_root_device(struct usb_hc * hc, int port);   /* or NULL */
void usb_detach(struct dev * d);
/* an interrupt IN transfer's end: its bytes in data */
void usb_intr_done(struct dev * d, int addr, int status, const unsigned char * data, int len);
/* an isochronous packet: its bytes; lost */
void usb_iso_packet(struct stream * st, const unsigned char * p, int len);
void usb_iso_lost(struct stream * st);
/* an OUT stream's next packet, from the class driver's ring into buf (at
   most st->max bytes): its length, or -1 if the ring has none; one sent
   (ok) or failed */
int usb_iso_next(struct stream * st, unsigned char * buf);
/* an OUT stream's packets to keep queued, in milliseconds: its class
   driver's choice (its ring header's ahead_ms), else DEFAULT */
int usb_out_ahead_ms(struct stream * st, int dflt);
void usb_iso_sent(struct stream * st, int ok);
/* a wait, every controller's events served meanwhile */
void usb_nap(long usec);
const char * usb_speed_name(int speed);

#endif
