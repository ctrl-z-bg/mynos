/*
 * QEMU's usb-host on MyNOS (ports/qemu, doc/decisions/usb.md, choice 10):
 * a real USB device for the guest, borrowed whole from usbd (usb/1), which
 * asks a person first. Control, bulk and interrupt OUT transfers go
 * through a thread of the device's (each waits for usbd's answer);
 * interrupt IN endpoints are read from the rings usbd fills, isochronous
 * ones (microphones, speakers, cameras) through usbd's streams, a packet
 * at a time (where usbd's controller has them: xHCI).
 *
 *   -device qemu-xhci -device usb-host,vendorid=0x0781,productid=0x5567
 *   -device qemu-xhci -device usb-host,hostport=1.2     (usb lists them)
 *
 * MyNOS team, 2026. GPL 2 or later, as QEMU.
 */

#include "qemu/osdep.h"
#include "qapi/error.h"
#include "qemu/error-report.h"
#include "qemu/main-loop.h"
#include "qemu/memalign.h"
#include "qemu/module.h"
#include "qemu/lockable.h"
#include "qemu/thread.h"
#include "qemu/timer.h"
#include "qom/object.h"
#include "migration/vmstate.h"
#include "system/system.h"
#include "hw/core/qdev-properties.h"
#include "hw/usb/usb.h"

#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>
#include <mynos_usb.h>

#define TYPE_USB_HOST_DEVICE "usb-host"
OBJECT_DECLARE_SIMPLE_TYPE(USBHostDevice, USB_HOST_DEVICE)

#define BULK_MAX 65536          /* a transfer's bytes, to usbd */
#define RING 4096               /* an interrupt endpoint's */
#define MAX_RINGS 8
#define MAX_STREAMS 4           /* as usbd's */
#define STREAM_MS 200           /* a stream's ring: the longest delay */
#define CUSHION_MS 32           /* and what is waited for before it flows */

typedef struct Request {
    USBPacket *p;               /* NULL once cancelled */
    bool control, in;
    int type, req, value, index;        /* a control request's */
    int ep;                     /* a bulk one's endpoint address */
    int iface;
    bool storage;               /* a drive's: always answered */
    int mps;                    /* its endpoint's packets */
    uint8_t *buf, *cbuf;
    int len, done;
    int status;
    QTAILQ_ENTRY(Request) next;
} Request;

typedef struct Ring {
    int iface;
    int ep;                     /* its endpoint's address */
    struct mynos_usb_ring_header *h;
} Ring;

/* an isochronous endpoint of an interface's setting. The guest's
   controller asks for (or gives) a packet at each interval by the guest's
   clock, usbd's by the real one's, a few ms at a time: some packets are
   held between the two */
typedef struct Stream {
    int iface;
    int ep;                     /* its endpoint's address */
    int feedback;               /* an OUT one's feedback endpoint, or 0 */
    unsigned int size;
    int cushion;                /* packets */
    bool flows;
    unsigned int written;       /* an OUT one's, told to usbd once it flows */
    int waiting;                /* the packets not told yet */
    struct mynos_usb_ring_header *h;
} Stream;

struct USBHostDevice {
    USBDevice parent_obj;
    uint32_t vendorid, productid;
    char *hostport;

    int port;                   /* usbd's */
    int id;                     /* the device's number, 0: none */
    int iface;                  /* its first interface: control requests name one */
    uint32_t storage;           /* the interfaces that are drives, a bit each */
    bool used;                  /* since its last configuration */
    uint8_t *cfg;
    int cfg_len;
    Ring rings[MAX_RINGS];
    int nrings;
    Stream streams[MAX_STREAMS];
    int nstreams;
    QEMUTimer *timer;           /* the rings looked at */

    QemuThread thread;
    bool running, quit;
    QemuMutex lock;             /* what follows */
    QemuCond cond;
    QTAILQ_HEAD(, Request) todo, finished;
    Request *now;
    QEMUBH *bh;
    Notifier exit;
};

/* ---- usb/1 ---- */

static void begin(wire_writer *w, int kind)
{
    wire_writer_init(w);
    wire_put_cstring(w, "usb/1");
    wire_put_int(w, kind);
}

/* a request sent (then a ring shared, on the same connection), its answer:
   the message, r past its ok; or NULL, why saying what went wrong */
static mynos_msg_t *call(USBHostDevice *s, wire_writer *w, wire_reader *r,
                         void *ring, size_t size, char *why, int why_size)
{
    mynos_msg_t *m = NULL;
    int ch = w->error ? -1 : mynos_connectToPort(s->port);

    snprintf(why, why_size, "usbd does not answer");
    if (ch >= 0) {
        if (mynos_send(ch, w->buf, w->len, 0) >= 0 &&
            (!ring || mynos_send(ch, ring, size, MYNOS_IPC_SHARED) >= 0) &&
            mynos_recv(ch, &m, 0, 0) >= 0) {
            wire_reader_init(r, m->start, m->size);
            if (wire_get_int(r) != 0) {
                wire_get_cstring(r, why, why_size);
                mynos_freeMsg(&m);
                m = NULL;
            }
        } else {
            m = NULL;
        }
        mynos_freeChannel(ch);
    }
    wire_writer_free(w);
    return m;
}

/* one whose answer is only that it went */
static bool call_unit(USBHostDevice *s, wire_writer *w, void *ring, size_t size,
                      char *why, int why_size)
{
    wire_reader r;
    mynos_msg_t *m = call(s, w, &r, ring, size, why, why_size);

    if (m) {
        mynos_freeMsg(&m);
        return true;
    }
    return false;
}

static int status_of(const char *why)
{
    if (strstr(why, "stalled") || strstr(why, "refused")) {
        return USB_RET_STALL;
    }
    if (strstr(why, "no such device") || strstr(why, "went") ||
        strstr(why, "not your") || strstr(why, "does not answer")) {
        return USB_RET_NODEV;
    }
    return USB_RET_IOERROR;
}

/* ---- the thread: one transfer after the other, each in its time ---- */

/* one step of a request: whether it is done (a bulk IN with nothing yet is
   not: tried again after the others) */
static bool step(USBHostDevice *s, Request *q)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *m;
    char why[96];
    unsigned int got = 0;
    const void *data;
    int n;

    if (q->control) {
        begin(&w, 5);
        wire_put_int(&w, s->id);
        wire_put_int(&w, q->iface);
        wire_put_int(&w, q->type);
        wire_put_int(&w, q->req);
        wire_put_int(&w, q->value);
        wire_put_int(&w, q->index);
        wire_put_string(&w, (char *)q->buf, q->in ? 0 : q->len);
        wire_put_int(&w, q->len);
        m = call(s, &w, &r, NULL, 0, why, sizeof(why));
        if (!m) {
            q->status = status_of(why);
            return true;
        }
        data = wire_get_string(&r, &got);
        if (q->in && data) {
            q->done = MIN(got, q->len);
            memcpy(q->buf, data, q->done);
        } else {
            q->done = q->len;
        }
        mynos_freeMsg(&m);
        q->status = USB_RET_SUCCESS;
        return true;
    }
    /* (a read whose time ends loses the packets that had come, on every
       controller of usbd's: one packet at a time but from drives, so that
       either it came or nothing did) */
    n = MIN(q->len - q->done, q->in && !q->storage ? q->mps : BULK_MAX);
    begin(&w, 8);
    wire_put_int(&w, s->id);
    wire_put_int(&w, q->iface);
    wire_put_int(&w, q->ep);
    wire_put_string(&w, (char *)q->buf + q->done, q->in ? 0 : n);
    wire_put_int(&w, n);
    /* (usbd serves nobody else meanwhile: a device that may have nothing
       to say, an adapter, is asked for a moment at a time: its reads must
       hold up neither what the guest sends nor MyNOS's other devices) */
    wire_put_int(&w, q->storage || !q->in ? 5000 : 1);
    m = call(s, &w, &r, NULL, 0, why, sizeof(why));
    if (!m) {
        if (q->in && !q->storage && strstr(why, "timed out")) {
            return false;
        }
        q->status = status_of(why);
        return true;
    }
    data = wire_get_string(&r, &got);
    if (q->in) {
        got = MIN(got, n);
        if (data) {
            memcpy(q->buf + q->done, data, got);
        }
    } else {
        got = n;
    }
    mynos_freeMsg(&m);
    q->done += got;
    q->status = USB_RET_SUCCESS;
    return q->done >= q->len || got < n;
}

static void *worker(void *opaque)
{
    USBHostDevice *s = opaque;

    qemu_mutex_lock(&s->lock);
    while (!s->quit) {
        Request *q = QTAILQ_FIRST(&s->todo);
        bool done;
        int before;

        if (!q) {
            qemu_cond_wait(&s->cond, &s->lock);
            continue;
        }
        QTAILQ_REMOVE(&s->todo, q, next);
        if (!q->p) {            /* cancelled before its turn */
            g_free(q->buf);
            g_free(q);
            continue;
        }
        s->now = q;
        qemu_mutex_unlock(&s->lock);
        before = q->done;
        done = step(s, q);
        qemu_mutex_lock(&s->lock);
        if (!done && q->done == before && QTAILQ_EMPTY(&s->todo) && !s->quit) {
            /* usbd's other callers' turn, unless the guest sends something */
            qemu_cond_timedwait(&s->cond, &s->lock, 3);
        }
        s->now = NULL;
        if (done) {
            QTAILQ_INSERT_TAIL(&s->finished, q, next);
            qemu_bh_schedule(s->bh);
        } else {
            QTAILQ_INSERT_TAIL(&s->todo, q, next);
        }
        qemu_cond_broadcast(&s->cond);
    }
    qemu_mutex_unlock(&s->lock);
    return NULL;
}

/* the finished ones handed to the guest's controller (the main loop) */
static void complete(void *opaque)
{
    USBHostDevice *s = opaque;
    USBDevice *udev = USB_DEVICE(s);
    bool gone = false;

    for (;;) {
        Request *q;
        USBPacket *p;

        qemu_mutex_lock(&s->lock);
        q = QTAILQ_FIRST(&s->finished);
        if (q) {
            QTAILQ_REMOVE(&s->finished, q, next);
        }
        qemu_mutex_unlock(&s->lock);
        if (!q) {
            break;
        }
        p = q->p;
        gone |= q->status == USB_RET_NODEV;
        if (p) {
            p->status = q->status;
            if (q->control) {
                if (q->in && q->done > 0) {
                    memcpy(q->cbuf, q->buf, q->done);
                }
                p->actual_length = q->done;
                usb_generic_async_ctrl_complete(udev, p);
            } else {
                if (q->in && q->done > 0) {
                    usb_packet_copy(p, q->buf, q->done);
                } else if (!q->in) {
                    p->actual_length = q->done;
                }
                usb_packet_complete(udev, p);
            }
        }
        g_free(q->buf);
        g_free(q);
    }
    if (gone && udev->attached) {
        warn_report("usb-host: the device is gone");
        usb_device_detach(udev);
    }
}

static void submit(USBHostDevice *s, Request *q)
{
    q->p->status = USB_RET_ASYNC;
    s->used = true;
    qemu_mutex_lock(&s->lock);
    QTAILQ_INSERT_TAIL(&s->todo, q, next);
    qemu_cond_broadcast(&s->cond);
    qemu_mutex_unlock(&s->lock);
}

static void cancel_packet(USBDevice *udev, USBPacket *p)
{
    USBHostDevice *s = USB_HOST_DEVICE(udev);
    Request *q;

    QEMU_LOCK_GUARD(&s->lock);
    QTAILQ_FOREACH(q, &s->todo, next) {
        if (q->p == p) {
            q->p = NULL;
        }
    }
    QTAILQ_FOREACH(q, &s->finished, next) {
        if (q->p == p) {
            q->p = NULL;
        }
    }
    if (s->now && s->now->p == p) {
        s->now->p = NULL;
    }
}

/* nothing asked for any more, and the thread idle: before the device is
   configured anew */
static void drain(USBHostDevice *s)
{
    Request *q;

    qemu_mutex_lock(&s->lock);
    QTAILQ_FOREACH(q, &s->todo, next) {
        q->p = NULL;
    }
    while (s->now) {
        s->now->p = NULL;
        qemu_cond_wait(&s->cond, &s->lock);
        QTAILQ_FOREACH(q, &s->todo, next) {
            q->p = NULL;
        }
    }
    qemu_mutex_unlock(&s->lock);
}

/* ---- interrupt IN endpoints ---- */

/* the shared memory freed: once usbd has ended what it wrote there (a
   configuration, a setting, the device given back), never before */
static void rings_end(USBHostDevice *s, int iface)      /* (-1: all) */
{
    int i, n = 0;

    for (i = 0; i < s->nrings; i++) {
        if (iface < 0 || s->rings[i].iface == iface) {
            qemu_vfree(s->rings[i].h);
        } else {
            s->rings[n++] = s->rings[i];
        }
    }
    s->nrings = n;
    n = 0;
    for (i = 0; i < s->nstreams; i++) {
        if (iface < 0 || s->streams[i].iface == iface) {
            qemu_vfree(s->streams[i].h);
        } else {
            s->streams[n++] = s->streams[i];
        }
    }
    s->nstreams = n;
}

static void ring_begin(USBHostDevice *s, int iface, int ep)
{
    size_t size = QEMU_ALIGN_UP(MYNOS_USB_RING_HEADER + RING, 4096);
    struct mynos_usb_ring_header *h;
    wire_writer w;
    char why[96];

    if (s->nrings == MAX_RINGS) {
        return;
    }
    h = qemu_memalign(4096, size);
    memset(h, 0, size);
    h->size = RING;
    begin(&w, 10);                      /* reports */
    wire_put_int(&w, s->id);
    wire_put_int(&w, iface);
    wire_put_int(&w, RING);
    if (!call_unit(s, &w, h, size, why, sizeof(why))) {
        warn_report("usb-host: interface %d: no interrupt endpoint: %s", iface, why);
        qemu_vfree(h);
        return;
    }
    s->rings[s->nrings].iface = iface;
    s->rings[s->nrings].ep = ep;
    s->rings[s->nrings++].h = h;
    timer_mod(s->timer, qemu_clock_get_ms(QEMU_CLOCK_REALTIME) + 5);
}

static Ring *ring_of(USBHostDevice *s, int ep)
{
    int i;

    for (i = 0; i < s->nrings; i++) {
        if (s->rings[i].ep == ep) {
            return &s->rings[i];
        }
    }
    return NULL;
}

/* a report came: the guest's controller told to ask for it */
static void look(void *opaque)
{
    USBHostDevice *s = opaque;
    USBDevice *udev = USB_DEVICE(s);
    bool ended = false;
    int i;

    for (i = 0; i < s->nrings; i++) {
        ended |= qatomic_load_acquire(&s->rings[i].h->ended);
    }
    for (i = 0; i < s->nstreams; i++) {
        ended |= qatomic_load_acquire(&s->streams[i].h->ended);
    }
    if (ended) {
        if (udev->attached) {
            warn_report("usb-host: the device is gone");
            usb_device_detach(udev);
        }
        return;
    }
    for (i = 0; i < s->nrings; i++) {
        struct mynos_usb_ring_header *h = s->rings[i].h;

        if (qatomic_load_acquire(&h->written) != h->read) {
            usb_wakeup(usb_ep_get(udev, USB_TOKEN_IN, s->rings[i].ep & 15), 0);
        }
    }
    timer_mod(s->timer, qemu_clock_get_ms(QEMU_CLOCK_REALTIME) + 5);
}

static void take_report(Ring *g, USBPacket *p)
{
    struct mynos_usb_ring_header *h = g->h;
    uint8_t *data = (uint8_t *)h + MYNOS_USB_RING_HEADER, b[256];
    unsigned int at = h->read;
    int i, n;

    if (qatomic_load_acquire(&h->written) == at) {
        p->status = USB_RET_NAK;
        return;
    }
    n = data[at & (RING - 1)];
    for (i = 0; i < n; i++) {
        b[i] = data[(at + 1 + i) & (RING - 1)];
    }
    qatomic_store_release(&h->read, at + 1 + n);
    if (n > p->iov.size) {
        p->status = USB_RET_BABBLE;
        return;
    }
    usb_packet_copy(p, b, n);
}

/* ---- isochronous endpoints ---- */

/* the stream of interface iface's setting, which usbd has made ready, if it
   has an isochronous endpoint: usbd's choice (its set_interface), the OUT
   one before an IN one, which is then its feedback */
static void stream_begin(USBHostDevice *s, int iface, int alt)
{
    USBDevice *udev = USB_DEVICE(s);
    uint8_t *in = NULL, *out = NULL, *e;
    int i, here = 0, max, per_s, interval;
    Stream *st;
    size_t size;
    wire_writer w;
    char why[96];

    for (i = 0; i + 2 <= s->cfg_len && s->cfg[i] >= 2 &&
                i + s->cfg[i] <= s->cfg_len; i += s->cfg[i]) {
        uint8_t *d = s->cfg + i;

        if (d[1] == USB_DT_INTERFACE && d[0] >= 9) {
            here = d[2] == iface && d[3] == alt;
        } else if (d[1] == USB_DT_ENDPOINT && d[0] >= 7 && here &&
                   (d[3] & 3) == USB_ENDPOINT_XFER_ISOC) {
            if (d[2] & USB_DIR_IN) {
                in = in ? in : d;
            } else {
                out = out ? out : d;
            }
        }
    }
    e = out ? out : in;
    if (!e || s->nstreams == MAX_STREAMS) {
        return;
    }
    st = &s->streams[s->nstreams];
    memset(st, 0, sizeof(*st));
    st->iface = iface;
    st->ep = e[2];
    if (out && in && ((out[0] >= 9 && out[8] == in[2]) || (in[3] >> 4 & 3) == 1)) {
        st->feedback = in[2];
    }
    /* its packets a second (bInterval: 2^(n-1) frames, or microframes) */
    interval = MIN(MAX(e[6], 1), 8) - 1;
    per_s = (udev->speed == USB_SPEED_FULL ? 1000 : 8000) >> interval;
    max = (e[4] | (e[5] & 7) << 8) *
          (udev->speed == USB_SPEED_HIGH ? 1 + (e[5] >> 3 & 3) : 1);
    st->cushion = MAX(per_s * CUSHION_MS / 1000, 2);
    st->size = pow2ceil(MIN(MAX((int64_t)(max + 4) * per_s * STREAM_MS / 1000,
                                16384), 1 << 22));
    size = QEMU_ALIGN_UP(MYNOS_USB_RING_HEADER + (size_t)st->size, 4096);
    st->h = qemu_memalign(4096, size);
    memset(st->h, 0, size);
    st->h->size = st->size;
    begin(&w, 7);                       /* stream, each packet whole */
    wire_put_int(&w, s->id);
    wire_put_int(&w, iface);
    wire_put_int(&w, -1);
    wire_put_int(&w, st->size);
    if (!call_unit(s, &w, st->h, size, why, sizeof(why))) {
        warn_report("usb-host: interface %d: no stream: %s", iface, why);
        qemu_vfree(st->h);
        return;
    }
    s->nstreams++;
    timer_mod(s->timer, qemu_clock_get_ms(QEMU_CLOCK_REALTIME) + 5);
}

static unsigned int packet_header(Stream *st, unsigned int at)
{
    uint8_t *data = (uint8_t *)st->h + MYNOS_USB_RING_HEADER;
    unsigned int v = 0;
    int i;

    for (i = 0; i < 4; i++) {
        v |= (unsigned int)data[(at + i) & (st->size - 1)] << (8 * i);
    }
    return v;
}

/* the next packet that came, for the guest. None: an empty one, and the
   cushion waited for again (time must not stop: an isochronous endpoint
   says no NAK) */
static void stream_in(Stream *st, USBPacket *p)
{
    struct mynos_usb_ring_header *h = st->h;
    uint8_t *data = (uint8_t *)h + MYNOS_USB_RING_HEADER;
    unsigned int at = h->read, written = qatomic_load_acquire(&h->written);
    unsigned int v, n, i, run;

    if (!st->flows) {
        for (i = 0, v = at; i < st->cushion && v != written; i++) {
            v += 4 + (packet_header(st, v) & 0xffff);
        }
        if (i < st->cushion) {
            return;
        }
        st->flows = true;
    }
    /* the guest behind by most of the ring: the oldest passed over */
    if (written - at > st->size / 4 * 3) {
        while (written - at > st->size / 4) {
            at += 4 + (packet_header(st, at) & 0xffff);
        }
    }
    if (at == written) {
        st->flows = false;
        return;
    }
    v = packet_header(st, at);
    n = v & 0xffff;
    at += 4;
    if (v & MYNOS_USB_PACKET_LOST) {
        p->status = USB_RET_IOERROR;
    } else if (n > p->iov.size) {
        p->status = USB_RET_BABBLE;
    } else {
        i = at & (st->size - 1);
        run = MIN(st->size - i, n);
        usb_packet_copy(p, data + i, run);
        usb_packet_copy(p, data, n - run);
    }
    qatomic_store_release(&h->read, at + n);
}

/* the guest's packet, after those before it. One that finds the ring full
   is lost; the ring found empty: the cushion gathered again before usbd
   sees any (it sends empty packets meanwhile) */
static void stream_out(Stream *st, USBPacket *p)
{
    struct mynos_usb_ring_header *h = st->h;
    uint8_t *data = (uint8_t *)h + MYNOS_USB_RING_HEADER;
    unsigned int n = usb_packet_size(p), read = qatomic_load_acquire(&h->read);
    unsigned int i, run;

    if (st->flows && read == st->written) {
        st->flows = false;
    }
    if (n > 0xffff || st->written - read + 4 + n > st->size) {
        p->actual_length = n;
        return;
    }
    for (i = 0; i < 4; i++) {
        data[(st->written + i) & (st->size - 1)] = n >> (8 * i);
    }
    st->written += 4;
    i = st->written & (st->size - 1);
    run = MIN(st->size - i, n);
    usb_packet_copy(p, data + i, run);
    usb_packet_copy(p, data, n - run);
    st->written += n;
    if (!st->flows) {
        if (++st->waiting < st->cushion) {
            return;
        }
        st->flows = true;
        st->waiting = 0;
    }
    qatomic_store_release(&h->written, st->written);
}

/* the last value of an OUT stream's feedback endpoint, as the device sent
   it: usbd reads it */
static void stream_feedback(Stream *st, USBPacket *p)
{
    unsigned int info = qatomic_load_acquire(&st->h->feedback_info);
    unsigned int v = qatomic_load_acquire(&st->h->feedback);
    int i, n = info & 15;
    uint8_t b[4];

    if (info >> 8 == 0 || n > 4 || n > p->iov.size) {
        return;
    }
    for (i = 0; i < n; i++) {
        b[i] = v >> (8 * i);
    }
    usb_packet_copy(p, b, n);
}

static void iso_packet(USBHostDevice *s, int ep, USBPacket *p)
{
    int i;

    for (i = 0; i < s->nstreams; i++) {
        Stream *st = &s->streams[i];

        if (st->ep == ep) {
            if (ep & USB_DIR_IN) {
                stream_in(st, p);
            } else {
                stream_out(st, p);
            }
            return;
        }
        if (st->feedback == ep) {
            stream_feedback(st, p);
            return;
        }
    }
    p->status = USB_RET_STALL;
}

/* ---- the device's configuration ---- */

/* its descriptors asked of usbd, its endpoints told to QEMU, the interrupt
   IN ones of interface rings (-1: of all) read from now on */
static bool endpoints(USBHostDevice *s, int rings)
{
    USBDevice *udev = USB_DEVICE(s);
    wire_writer w;
    wire_reader r;
    mynos_msg_t *m;
    char why[96];
    unsigned int len = 0;
    const char *data;
    int i, iface = -1, alt = 0, n = 0, first = -1;

    begin(&w, 2);                       /* configuration */
    wire_put_int(&w, s->id);
    m = call(s, &w, &r, NULL, 0, why, sizeof(why));
    if (!m) {
        return false;
    }
    data = wire_get_string(&r, &len);
    g_free(s->cfg);
    s->cfg = g_memdup2(data, len);
    s->cfg_len = data ? len : 0;
    mynos_freeMsg(&m);

    usb_ep_reset(udev);
    s->storage = 0;
    for (i = 0; i + 2 <= s->cfg_len && s->cfg[i] >= 2 &&
                i + s->cfg[i] <= s->cfg_len; i += s->cfg[i]) {
        uint8_t *d = s->cfg + i;

        if (d[1] == USB_DT_CONFIG && d[0] >= 9) {
            udev->configuration = d[5];
        } else if (d[1] == USB_DT_INTERFACE && d[0] >= 9) {
            iface = d[2];
            alt = d[3];
            if (first < 0) {
                first = iface;
            }
            if (alt == 0) {
                n++;
            }
            if (d[5] == USB_CLASS_MASS_STORAGE) {
                s->storage |= 1u << (iface & 31);
            }
        } else if (d[1] == USB_DT_ENDPOINT && d[0] >= 7 && iface >= 0 &&
                   iface < USB_MAX_INTERFACES && (d[2] & 15) &&
                   alt == udev->altsetting[iface]) {
            int pid = d[2] & USB_DIR_IN ? USB_TOKEN_IN : USB_TOKEN_OUT;
            int ep = d[2] & 15, type = d[3] & 3;

            usb_ep_set_type(udev, pid, ep, type);
            usb_ep_set_ifnum(udev, pid, ep, iface);
            usb_ep_set_max_packet_size(udev, pid, ep, d[4] | d[5] << 8);
            usb_ep_set_halted(udev, pid, ep, 0);
            if ((rings < 0 || rings == iface) && alt == 0 && type == USB_ENDPOINT_XFER_INT &&
                pid == USB_TOKEN_IN) {
                ring_begin(s, iface, d[2]);
            }
        }
    }
    udev->ninterfaces = n;
    s->iface = MAX(first, 0);
    return true;
}

/* the configuration whose value this is chosen, all of it from the start */
static bool configure(USBHostDevice *s, int value)
{
    USBDevice *udev = USB_DEVICE(s);
    wire_writer w;
    char why[96];

    drain(s);
    timer_del(s->timer);
    begin(&w, 12);
    wire_put_int(&w, s->id);
    wire_put_int(&w, value);
    if (!call_unit(s, &w, NULL, 0, why, sizeof(why))) {
        warn_report("usb-host: configuration %d: %s", value, why);
        return false;
    }
    rings_end(s, -1);
    memset(udev->altsetting, 0, sizeof(udev->altsetting));
    s->used = false;
    return endpoints(s, -1);
}

static void handle_reset(USBDevice *udev)
{
    USBHostDevice *s = USB_HOST_DEVICE(udev);

    if (s->id && s->used) {
        configure(s, udev->configuration);
    }
}

/* an endpoint whose transfers go through the thread, and usbd's bulk */
static bool waited(USBDevice *udev, int pid, int ep)
{
    int type = usb_ep_get_type(udev, pid, ep);

    return type == USB_ENDPOINT_XFER_BULK ||
           (type == USB_ENDPOINT_XFER_INT && pid == USB_TOKEN_OUT);
}

static void handle_control(USBDevice *udev, USBPacket *p, int request, int value,
                           int index, int length, uint8_t *data)
{
    USBHostDevice *s = USB_HOST_DEVICE(udev);
    wire_writer w;
    char why[96];
    Request *q;
    bool done;
    int ep;

    if (!s->id) {
        p->status = USB_RET_NODEV;
        return;
    }
    switch (request) {
    case DeviceOutRequest | USB_REQ_SET_ADDRESS:
        udev->addr = value;
        return;
    case DeviceOutRequest | USB_REQ_SET_CONFIGURATION:
        if ((value & 0xff) != 0 && !configure(s, value & 0xff)) {
            p->status = USB_RET_STALL;
        }
        return;
    case InterfaceOutRequest | USB_REQ_SET_INTERFACE:
        begin(&w, 6);
        wire_put_int(&w, s->id);
        wire_put_int(&w, index);
        wire_put_int(&w, value);
        if (index >= USB_MAX_INTERFACES) {
            wire_writer_free(&w);
            p->status = USB_RET_STALL;
            return;
        }
        s->used = true;
        done = call_unit(s, &w, NULL, 0, why, sizeof(why));
        rings_end(s, index);            /* (usbd has ended them, either way) */
        if (!done) {
            warn_report("usb-host: interface %d, setting %d: %s", index, value, why);
            p->status = USB_RET_STALL;
            return;
        }
        udev->altsetting[index] = value;
        endpoints(s, index);
        stream_begin(s, index, value);
        return;
    case EndpointOutRequest | USB_REQ_CLEAR_FEATURE:
        ep = index & 15;
        if (value == 0 && ep &&
            waited(udev, index & USB_DIR_IN ? USB_TOKEN_IN : USB_TOKEN_OUT, ep)) {
            /* (usbd's side of the endpoint is made new too) */
            begin(&w, 9);
            wire_put_int(&w, s->id);
            wire_put_int(&w, usb_ep_get(udev, index & USB_DIR_IN ?
                                        USB_TOKEN_IN : USB_TOKEN_OUT, ep)->ifnum);
            wire_put_int(&w, index & 0xff);
            if (!call_unit(s, &w, NULL, 0, why, sizeof(why))) {
                p->status = USB_RET_STALL;
            }
            usb_ep_set_halted(udev, index & USB_DIR_IN ? USB_TOKEN_IN : USB_TOKEN_OUT,
                              ep, 0);
            return;
        }
        break;
    }
    if (length > 4096) {
        p->status = USB_RET_STALL;
        return;
    }
    q = g_new0(Request, 1);
    q->p = p;
    q->control = true;
    q->type = request >> 8;
    q->req = request & 0xff;
    q->in = q->type & USB_DIR_IN;
    q->value = value;
    q->index = index;
    q->iface = s->iface;
    q->len = length;
    q->buf = g_malloc0(length + 1);
    q->cbuf = data;
    if (!q->in) {
        memcpy(q->buf, data, length);
    }
    submit(s, q);
}

static void handle_data(USBDevice *udev, USBPacket *p)
{
    USBHostDevice *s = USB_HOST_DEVICE(udev);
    bool in = p->pid == USB_TOKEN_IN;
    int ep = p->ep->nr | (in ? USB_DIR_IN : 0);
    Request *q;
    Ring *g;

    if (!s->id) {
        p->status = USB_RET_NODEV;
        return;
    }
    if (p->ep->halted) {
        p->status = USB_RET_STALL;
        return;
    }
    if (waited(udev, p->pid, p->ep->nr)) {
        if (p->stream) {
            p->status = USB_RET_STALL;
            return;
        }
        q = g_new0(Request, 1);
        q->p = p;
        q->in = in;
        q->ep = ep;
        q->iface = p->ep->ifnum;
        q->storage = s->storage >> (q->iface & 31) & 1;
        q->mps = MAX(p->ep->max_packet_size, 1);
        q->len = usb_packet_size(p);
        q->buf = g_malloc0(q->len + 1);
        if (!in) {
            usb_packet_copy(p, q->buf, q->len);
            p->actual_length = 0;
        }
        submit(s, q);
        return;
    }
    if (usb_ep_get_type(udev, p->pid, p->ep->nr) == USB_ENDPOINT_XFER_ISOC) {
        iso_packet(s, ep, p);
        return;
    }
    g = in ? ring_of(s, ep) : NULL;
    if (g) {
        take_report(g, p);
    } else {
        p->status = USB_RET_STALL;
    }
}

/* ---- found, borrowed, given back ---- */

static int find(USBHostDevice *s, int *speed, char *name, int name_size)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *m;
    char why[96], place[32], sp[16], text[80];
    int n, k, i, id, found = 0;

    begin(&w, 0);                       /* devices */
    m = call(s, &w, &r, NULL, 0, why, sizeof(why));
    if (!m) {
        return 0;
    }
    wire_get_int(&r);                   /* (the changes' counter) */
    n = wire_get_int(&r);
    while (n-- > 0 && !r.error) {
        int vendor, product;

        id = wire_get_int(&r);
        wire_get_cstring(&r, place, sizeof(place));
        vendor = wire_get_int(&r);
        product = wire_get_int(&r);
        wire_get_int(&r);               /* its class */
        wire_get_cstring(&r, sp, sizeof(sp));
        wire_get_cstring(&r, text, sizeof(text));
        k = wire_get_int(&r);
        for (i = 0; i < 5 * k && !r.error; i++) {
            wire_get_int(&r);           /* (its interfaces) */
        }
        if (r.error || found ||
            (s->vendorid && s->vendorid != vendor) ||
            (s->productid && s->productid != product) ||
            (s->hostport && strcmp(s->hostport, place))) {
            continue;
        }
        found = id;
        *speed = !strcmp(sp, "low") ? USB_SPEED_LOW : !strcmp(sp, "full") ? USB_SPEED_FULL :
                 !strcmp(sp, "super") ? USB_SPEED_SUPER : USB_SPEED_HIGH;
        snprintf(name, name_size, "%04x:%04x %s", vendor, product, text);
    }
    mynos_freeMsg(&m);
    return found;
}

static void give_back(USBHostDevice *s)
{
    wire_writer w;
    char why[96];

    if (s->id) {
        begin(&w, 4);                   /* release: all of it */
        wire_put_int(&w, s->id);
        wire_put_int(&w, s->iface);
        call_unit(s, &w, NULL, 0, why, sizeof(why));
        s->id = 0;
    }
}

static void at_exit(Notifier *n, void *data)
{
    give_back(container_of(n, USBHostDevice, exit));
}

static void host_realize(USBDevice *udev, Error **errp)
{
    USBHostDevice *s = USB_HOST_DEVICE(udev);
    wire_writer w;
    wire_reader r;
    mynos_msg_t *m;
    char why[96], name[96];
    int id, speed = USB_SPEED_HIGH;

    if (!s->vendorid && !s->productid && !s->hostport) {
        error_setg(errp, "which device? hostport=PLACE, or vendorid=0x...,productid=0x... "
                   "(MyNOS's usb lists them)");
        return;
    }
    s->port = mynos_registryLookUp((char *)"usb");
    if (s->port < 0) {
        error_setg(errp, "no USB service (usbd)");
        return;
    }
    id = find(s, &speed, name, sizeof(name));
    if (!id) {
        error_setg(errp, "no such USB device in MyNOS (its command usb lists them)");
        return;
    }
    info_report("usb-host: %s: MyNOS asks you whether the guest may have it: the Approvals "
                "window, or the command approve in another terminal (2 minutes)", name);
    begin(&w, 15);                      /* borrow */
    wire_put_int(&w, id);
    m = call(s, &w, &r, NULL, 0, why, sizeof(why));
    if (!m) {
        error_setg(errp, "%s: %s", name, strcmp(why, "unknown request") ? why :
                   "this MyNOS lends no USB devices yet: a newer one does");
        return;
    }
    s->id = wire_get_int(&r);
    mynos_freeMsg(&m);

    QTAILQ_INIT(&s->todo);
    QTAILQ_INIT(&s->finished);
    qemu_mutex_init(&s->lock);
    qemu_cond_init(&s->cond);
    s->timer = timer_new_ms(QEMU_CLOCK_REALTIME, look, s);
    s->bh = qemu_bh_new_guarded(complete, s, &DEVICE(s)->mem_reentrancy_guard);
    udev->flags |= 1 << USB_DEV_FLAG_IS_HOST;
    udev->speed = speed;
    udev->speedmask = 1 << speed;
    snprintf(udev->product_desc, sizeof(udev->product_desc), "%s", name);
    s->exit.notify = at_exit;
    qemu_add_exit_notifier(&s->exit);
    qemu_thread_create(&s->thread, "mynos-usb", worker, s, QEMU_THREAD_JOINABLE);
    s->running = true;
    endpoints(s, -1);
}

static void host_unrealize(USBDevice *udev)
{
    USBHostDevice *s = USB_HOST_DEVICE(udev);
    Request *q;

    if (!s->running) {
        return;
    }
    drain(s);
    qemu_mutex_lock(&s->lock);
    s->quit = true;
    qemu_cond_broadcast(&s->cond);
    qemu_mutex_unlock(&s->lock);
    qemu_thread_join(&s->thread);
    s->running = false;
    qemu_remove_exit_notifier(&s->exit);
    timer_del(s->timer);
    give_back(s);
    rings_end(s, -1);
    timer_free(s->timer);
    qemu_bh_delete(s->bh);
    while ((q = QTAILQ_FIRST(&s->todo)) != NULL) {
        QTAILQ_REMOVE(&s->todo, q, next);
        g_free(q->buf);
        g_free(q);
    }
    while ((q = QTAILQ_FIRST(&s->finished)) != NULL) {
        QTAILQ_REMOVE(&s->finished, q, next);
        g_free(q->buf);
        g_free(q);
    }
    qemu_cond_destroy(&s->cond);
    qemu_mutex_destroy(&s->lock);
    g_free(s->cfg);
}

static const VMStateDescription vmstate_host = {
    .name = "usb-host",
    .unmigratable = 1,
};

static const Property host_properties[] = {
    DEFINE_PROP_STRING("hostport", USBHostDevice, hostport),
    DEFINE_PROP_UINT32("vendorid", USBHostDevice, vendorid, 0),
    DEFINE_PROP_UINT32("productid", USBHostDevice, productid, 0),
};

static void host_class_init(ObjectClass *klass, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(klass);
    USBDeviceClass *uc = USB_DEVICE_CLASS(klass);

    uc->realize = host_realize;
    uc->unrealize = host_unrealize;
    uc->product_desc = "USB Host Device";
    uc->cancel_packet = cancel_packet;
    uc->handle_data = handle_data;
    uc->handle_control = handle_control;
    uc->handle_reset = handle_reset;
    dc->vmsd = &vmstate_host;
    dc->desc = "a USB device of MyNOS's, for the guest";
    device_class_set_props(dc, host_properties);
    set_bit(DEVICE_CATEGORY_BRIDGE, dc->categories);
}

static const TypeInfo host_types[] = {
    {
        .name = TYPE_USB_HOST_DEVICE,
        .parent = TYPE_USB_DEVICE,
        .instance_size = sizeof(USBHostDevice),
        .class_init = host_class_init,
    },
};

DEFINE_TYPES(host_types)
module_obj(TYPE_USB_HOST_DEVICE);
module_kconfig(USB);
