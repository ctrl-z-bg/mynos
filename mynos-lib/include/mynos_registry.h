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

#ifndef __MYNOS_REGISTRY_H__
#define __MYNOS_REGISTRY_H__

/* registry/1, typed IPC (mynos_wire.h; module Registry in OCaml): a
   request is "registry/1", its case and its arguments; the reply Ok and
   the value, or Error and a message starting with not_found, exists or
   invalid. The registry answers at the well-known port MYNOS_PORT_REGISTRY,
   and is in its own table as "registry" (so that it can describe itself).
   A name belongs to the process that registered it while it runs. */
#define REGISTRY_PROTOCOL "registry/1"
#define REGISTRY_REGISTER 0   /* (name:S) -> I: a new port, now the caller's   */
#define REGISTRY_LOOKUP   1   /* (name:S) -> I: the port of a name            */
#define REGISTRY_LIST     2   /* U -> L<(name:S,port:I,owner:I)>: every name  */
#define REGISTRY_KEEP     3   /* (name:S) -> U: registered from now on by the
                                 caller's children only (init's, for a name
                                 with more than one provider:
                                 doc/decisions/service-providers.md)         */
#define REGISTRY_ALLOW    5   /* (ns:I, names:L<S>) -> U: the services a confined
                                 namespace may look up, whole: the others are
                                 not there for it (mountd, from the profile;
                                 with MYNOS_PRIV_NS; mynos-belk)              */
#define REGISTRY_UNREGISTER 4 /* (name:S) -> U: the name given back, by the
                                 process that registered it (ipc unimport,
                                 mynos-txii); its port is the caller's to free */
#define REGISTRY_OPENED   6   /* U -> L<(name:S,user:I,owner:I)>: what the users'
                                 programs opened to the other users           */

/* 63 since 2026-12-01 (20 until then): "classroom-pi-12/fatfs", the
   proxy names of remote IPC (doc/decisions/remote-ipc.md) */
#define MAXNAMELEN 63

/* a name of the registry: its port and the process that registered it */
typedef struct {
  char name[MAXNAMELEN + 1];
  int port;
  int owner;
} mynos_reg_entry_t;

/* the port of a new name (MYNOS_ERR_INVALID if it is taken) */
int mynos_registryRegister(char * name);
/* the port of a name (MYNOS_ERR_INVALID if there is none): our user's or the
   system's. "chat@ale", "chat@1001": the user ale's, if ale's program opened it
   (mynos_openPort); a plain name never is another user's
   (doc/decisions/users.md) */
int mynos_registryLookUp(char * name);
/* the names registered by live processes, at most max: how many */
int mynos_registryList(mynos_reg_entry_t * buf, int max);

#endif
