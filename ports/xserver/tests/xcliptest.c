/*
 * xcliptest: both sides of Xmynos's clipboard (src/wm.c), for
 * ports/xserver/check.sh, without a mouse:
 *   xcliptest x-set TEXT SECONDS   an X program copies TEXT (CLIPBOARD) and
 *                                  answers who pastes, SECONDS long
 *   xcliptest x-get                an X program pastes: what CLIPBOARD has
 *   xcliptest mynos-set TEXT       a MyNOS program copies (clipboard/1)
 *   xcliptest mynos-get            a MyNOS program pastes
 * What is pasted goes to the standard output, or "(nothing)". Built by
 * inside.sh into build/xserver-ARCH/test, not in the package.
 *
 * MyNOS team, 2026. MIT licence, as the X server.
 */
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <xcb/xcb.h>
#include <mynos.h>
#include <mynos_registry.h>
#include <mynos_wire.h>

static xcb_connection_t *c;
static xcb_window_t me;

static xcb_atom_t
atom(const char *name)
{
    xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, strlen(name), name), NULL);
    xcb_atom_t a = r ? r->atom : XCB_ATOM_NONE;

    free(r);
    return a;
}

static int
x_open(void)
{
    xcb_screen_t *s;
    uint32_t v = XCB_EVENT_MASK_PROPERTY_CHANGE;

    c = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(c)) {
        fprintf(stderr, "xcliptest: no X server (DISPLAY?)\n");
        return -1;
    }
    s = xcb_setup_roots_iterator(xcb_get_setup(c)).data;
    me = xcb_generate_id(c);
    xcb_create_window(c, 0, me, s->root, 0, 0, 1, 1, 0, XCB_WINDOW_CLASS_INPUT_OUTPUT, s->root_visual,
                      XCB_CW_EVENT_MASK, &v);
    xcb_flush(c);
    return 0;
}

/* the event of a type, waited for at most ms */
static xcb_generic_event_t *
wait_for(int type, int ms)
{
    struct pollfd p = { xcb_get_file_descriptor(c), POLLIN, 0 };
    struct timespec t0, t1;

    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (;;) {
        xcb_generic_event_t *e;
        int left;

        while ((e = xcb_poll_for_event(c))) {
            if ((e->response_type & 0x7F) == type)
                return e;
            free(e);
        }
        clock_gettime(CLOCK_MONOTONIC, &t1);
        left = ms - (int) ((t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000);
        if (left <= 0 || xcb_connection_has_error(c))
            return NULL;
        poll(&p, 1, left);
    }
}

static int
x_get(void)
{
    xcb_atom_t clip = atom("CLIPBOARD"), utf8 = atom("UTF8_STRING"), prop = atom("XCLIPTEST");
    xcb_selection_notify_event_t *e;
    xcb_get_property_reply_t *r;

    xcb_convert_selection(c, me, clip, utf8, prop, XCB_CURRENT_TIME);
    xcb_flush(c);
    if (!(e = (xcb_selection_notify_event_t *) wait_for(XCB_SELECTION_NOTIFY, 3000)) || !e->property) {
        printf("(nothing)\n");
        free(e);
        return 1;
    }
    free(e);
    r = xcb_get_property_reply(c, xcb_get_property(c, 1, me, prop, XCB_GET_PROPERTY_TYPE_ANY, 0, 1 << 20), NULL);
    if (!r || !xcb_get_property_value_length(r)) {
        printf("(nothing)\n");
        free(r);
        return 1;
    }
    printf("%.*s\n", xcb_get_property_value_length(r), (char *) xcb_get_property_value(r));
    free(r);
    return 0;
}

static int
x_set(const char *text, int seconds)
{
    xcb_atom_t clip = atom("CLIPBOARD"), utf8 = atom("UTF8_STRING"), targets = atom("TARGETS");
    struct timespec t0, t1;

    xcb_set_selection_owner(c, me, clip, XCB_CURRENT_TIME);
    xcb_flush(c);
    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (;;) {
        xcb_selection_request_event_t *e;
        xcb_selection_notify_event_t o;
        int left;

        clock_gettime(CLOCK_MONOTONIC, &t1);
        left = seconds * 1000 - (int) ((t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000);
        if (left <= 0)
            return 0;
        if (!(e = (xcb_selection_request_event_t *) wait_for(XCB_SELECTION_REQUEST, left)))
            continue;
        memset(&o, 0, sizeof o);
        o.response_type = XCB_SELECTION_NOTIFY;
        o.time = e->time;
        o.requestor = e->requestor;
        o.selection = e->selection;
        o.target = e->target;
        if (e->target == targets) {
            xcb_atom_t t[2] = { targets, utf8 };

            xcb_change_property(c, XCB_PROP_MODE_REPLACE, e->requestor, e->property, XCB_ATOM_ATOM, 32, 2, t);
            o.property = e->property;
        }
        else if (e->target == utf8 || e->target == XCB_ATOM_STRING) {
            xcb_change_property(c, XCB_PROP_MODE_REPLACE, e->requestor, e->property, e->target, 8,
                                strlen(text), text);
            o.property = e->property;
        }
        xcb_send_event(c, 0, e->requestor, XCB_EVENT_MASK_NO_EVENT, (char *) &o);
        xcb_flush(c);
        free(e);
    }
}

/* clipboard/1: set_item 3 (kind 0, a text), get_item 2 */
static int
mynos_call(int kind, const char *text)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg = NULL;
    int port = mynos_registryLookUp((char *) "clipboard"), ch, ok;

    if (port < 0 || (ch = mynos_connectToPort(port)) < 0) {
        fprintf(stderr, "xcliptest: no clipboard service\n");
        return 1;
    }
    wire_writer_init(&w);
    wire_put_cstring(&w, "clipboard/1");
    wire_put_int(&w, kind);
    if (text) {
        wire_put_int(&w, 0);
        wire_put_string(&w, text, strlen(text));
    }
    ok = !w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &msg, 0, 3000) >= 0;
    wire_writer_free(&w);
    mynos_freeChannel(ch);
    if (!ok)
        return 1;
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) != 0) {
        mynos_freeMsg(&msg);
        return 1;
    }
    if (!text) {
        unsigned int n = 0;
        const char *s = NULL;

        if (wire_get_bool(&r) && wire_get_int(&r) == 0)
            s = wire_get_string(&r, &n);
        if (s && !r.error)
            printf("%.*s\n", (int) n, s);
        else
            printf("(nothing)\n");
    }
    mynos_freeMsg(&msg);
    return 0;
}

int
main(int argc, char **argv)
{
    if (argc == 4 && !strcmp(argv[1], "x-set"))
        return x_open() < 0 ? 1 : x_set(argv[2], atoi(argv[3]));
    if (argc == 2 && !strcmp(argv[1], "x-get"))
        return x_open() < 0 ? 1 : x_get();
    if (argc == 3 && !strcmp(argv[1], "mynos-set"))
        return mynos_call(3, argv[2]);
    if (argc == 2 && !strcmp(argv[1], "mynos-get"))
        return mynos_call(2, NULL);
    fprintf(stderr, "usage: xcliptest x-set TEXT SECONDS | x-get | mynos-set TEXT | mynos-get\n");
    return 2;
}
