/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

#include "../include/mynos.h"
#include "../include/mynos_wire.h"

#include <stdlib.h>
#include <stdio.h>
#include <unistd.h>
#include <string.h>
#include "inside.h"

/* All services start together at boot, so a client can run before the
   registry has opened its port: retry for up to two seconds. */
static int connectToRegistry(void) {
  int channel, tries;
  for (tries = 0; tries < 200; tries++) {
    channel = mynos_connectToPort(MYNOS_PORT_REGISTRY);
    if (channel != MYNOS_ERR_INVALID)
      return channel;
    mynos_sleep(10000);
  }
  return channel;
}

/* a registry/1 request (mynos_registry.h): the reply's reader on Ok (the
   caller frees *msg), MYNOS_ERR_INVALID on an Error reply, or another error */
static int registry_call(wire_writer * w, wire_reader * r, mynos_msg_t ** msg)
{
  int channel;
  if (w->error) { wire_writer_free(w); return MYNOS_ERR_FULL; }
  __mynos_inside_begin();               /* (the request, connection to end: inside.h) */
  channel = connectToRegistry();
  if (channel < 0) { __mynos_inside_end(); wire_writer_free(w); return channel; }
  mynos_send(channel, w->buf, w->len, 0);
  wire_writer_free(w);
  if (mynos_recv(channel, msg, 0, 0) < 0) {
    mynos_freeChannel(channel);
    __mynos_inside_end();
    return MYNOS_ERR_BROKEN;
  }
  mynos_freeChannel(channel);
  __mynos_inside_end();
  wire_reader_init(r, (*msg)->start, (*msg)->size);
  if (wire_get_int(r) != 0) {           /* Error: taken, not found, invalid */
    mynos_freeMsg(msg);
    return MYNOS_ERR_INVALID;
  }
  return 0;
}

static void registry_start(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, REGISTRY_PROTOCOL);
  wire_put_int(w, kind);
}

/* register or look up a name: its port, or an error */
static int name_request(int kind, const char * name)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int ret;
  long long port;

  if (strlen(name) > MAXNAMELEN) return MYNOS_ERR_INVALID;
  registry_start(&w, kind);
  wire_put_cstring(&w, name);
  if ((ret = registry_call(&w, &r, &msg)) < 0) return ret;
  port = wire_get_int(&r);
  ret = r.error ? MYNOS_ERR_INVALID : (int)port;
  mynos_freeMsg(&msg);
  return ret;
}

int mynos_registryRegister(char * name) {
  return name_request(REGISTRY_REGISTER, name);
}

/* NAME@USER as the registry takes it, NAME@NUMBER: userd says the number
   (users/1, 0 "list"). 0, or an error */
static int whose_name(const char * name, const char * at, char * out)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  char who[MAXNAMELEN + 1], group[MAXNAMELEN + 1], home[256];
  long long n, k, number, found = -1;
  int port = mynos_registryLookUp("users"), c;

  __mynos_inside_begin();               /* (the request, connection to end: inside.h) */
  if (port < 0 || (c = mynos_connectToPort(port)) < 0) { __mynos_inside_end(); return MYNOS_ERR_INVALID; }
  wire_writer_init(&w);
  wire_put_cstring(&w, "users/1");
  wire_put_int(&w, 0);
  if (!w.error && mynos_send(c, w.buf, w.len, 0) >= 0 && mynos_recv(c, &msg, 0, 5000) >= 0) {
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0)
      for (n = wire_get_int(&r); n > 0 && !r.error && found < 0; n--) {
        wire_get_cstring(&r, who, sizeof who);
        number = wire_get_int(&r);
        wire_get_cstring(&r, home, sizeof home);
        for (k = wire_get_int(&r); k > 0 && !r.error; k--) wire_get_cstring(&r, group, sizeof group);
        wire_get_bool(&r);                      /* (has it a password) */
        if (!r.error && !strcmp(who, at + 1)) found = number;
      }
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel(c);
  __mynos_inside_end();
  if (found < 0 || snprintf(out, MAXNAMELEN + 1, "%.*s@%lld", (int)(at - name), name, found) > MAXNAMELEN)
    return MYNOS_ERR_INVALID;
  return 0;
}

/* "port:N": the port itself, for who is told it and could not find the name:
   a command that sudo makes the system's, whose console is a user's window
   (doc/decisions/users.md) */
int mynos_registryLookUp(char * name) {
  const char * at = strrchr(name, '@');
  char full[MAXNAMELEN + 1];
  if (!strncmp(name, "port:", 5)) return atoi(name + 5);
  if (at && (at[1] < '0' || at[1] > '9')) {     /* (a user's name begins with a letter) */
    int ret = whose_name(name, at, full);
    return ret < 0 ? ret : name_request(REGISTRY_LOOKUP, full);
  }
  return name_request(REGISTRY_LOOKUP, name);
}

/* the names registered by live processes, at most max: how many */
int mynos_registryList(mynos_reg_entry_t * buf, int max) {
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  long long n, i;
  int ret;

  registry_start(&w, REGISTRY_LIST);
  if ((ret = registry_call(&w, &r, &msg)) < 0) return ret;
  n = wire_get_int(&r);
  for (i = 0; i < n && !r.error; i++) {
    char name[MAXNAMELEN + 1];
    wire_get_cstring(&r, name, sizeof name);
    long long port = wire_get_int(&r), owner = wire_get_int(&r);
    if (r.error || i >= max) continue;
    memset(&buf[i], 0, sizeof buf[i]);
    strncpy(buf[i].name, name, sizeof buf[i].name - 1);
    buf[i].port = (int)port;
    buf[i].owner = (int)owner;
  }
  ret = r.error ? MYNOS_ERR_INVALID : (int)(n < max ? n : max);
  mynos_freeMsg(&msg);
  return ret;
}
