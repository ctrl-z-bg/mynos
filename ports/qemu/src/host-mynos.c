/*
 * QEMU's usb-host on MyNOS (ports/qemu, doc/decisions/usb.md, choice 10):
 * a real USB device for the guest, borrowed whole from usbd (usb/1), which
 * asks a person first. Control and bulk transfers go through a thread of
 * the device's (each waits for usbd's answer); interrupt IN endpoints are
 * read from the rings usbd fills. No isochronous endpoints (microphones,
 * speakers, cameras), no interrupt OUT.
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
    int ep;                     /* its endpoint's address */
    struct mynos_usb_ring_header *h;
} Ring;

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

static void rings_end(USBHostDevice *s)
{
    timer_del(s->timer);
    while (s->nrings > 0) {
        qemu_vfree(s->rings[--s->nrings].h);
    }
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
    int i;

    for (i = 0; i < s->nrings; i++) {
        struct mynos_usb_ring_header *h = s->rings[i].h;

        if (qatomic_load_acquire(&h->ended)) {
            if (udev->attached) {
                warn_report("usb-host: the device is gone");
                usb_device_detach(udev);
            }
            return;
        }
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

/* ---- the device's configuration ---- */

/* its descriptors asked of usbd, its endpoints told to QEMU */
static bool endpoints(USBHostDevice *s, bool rings)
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
            if (rings && alt == 0 && type == USB_ENDPOINT_XFER_INT &&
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
    rings_end(s);
    begin(&w, 12);
    wire_put_int(&w, s->id);
    wire_put_int(&w, value);
    if (!call_unit(s, &w, NULL, 0, why, sizeof(why))) {
        warn_report("usb-host: configuration %d: %s", value, why);
        return false;
    }
    memset(udev->altsetting, 0, sizeof(udev->altsetting));
    s->used = false;
    return endpoints(s, true);
}

static void handle_reset(USBDevice *udev)
{
    USBHostDevice *s = USB_HOST_DEVICE(udev);

    if (s->id && s->used) {
        configure(s, udev->configuration);
    }
}

static void handle_control(USBDevice *udev, USBPacket *p, int request, int value,
                           int index, int length, uint8_t *data)
{
    USBHostDevice *s = USB_HOST_DEVICE(udev);
    wire_writer w;
    char why[96];
    Request *q;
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
        if (index >= USB_MAX_INTERFACES ||
            !call_unit(s, &w, NULL, 0, why, sizeof(why))) {
            p->status = USB_RET_STALL;
            return;
        }
        udev->altsetting[index] = value;
        endpoints(s, false);
        return;
    case EndpointOutRequest | USB_REQ_CLEAR_FEATURE:
        ep = index & 15;
        if (value == 0 && ep &&
            usb_ep_get_type(udev, index & USB_DIR_IN ? USB_TOKEN_IN : USB_TOKEN_OUT,
                            ep) == USB_ENDPOINT_XFER_BULK) {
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
    switch (usb_ep_get_type(udev, p->pid, p->ep->nr)) {
    case USB_ENDPOINT_XFER_BULK:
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
    case USB_ENDPOINT_XFER_INT:
        g = in ? ring_of(s, ep) : NULL;
        if (g) {
            take_report(g, p);
            return;
        }
        /* fall through */
    default:
        warn_report_once("usb-host: endpoint %02x: isochronous and interrupt OUT "
                         "endpoints are not carried", ep);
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
    endpoints(s, true);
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
    rings_end(s);
    give_back(s);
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
