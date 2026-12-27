/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

#ifndef __MYNOS_MOUNT_H__
#define __MYNOS_MOUNT_H__

/* mount/1, typed IPC (mynos_wire.h; module Mount in OCaml): the mount
   tables, kept by mountd (mynos-ewyy.1, doc/decisions/filesystem.md).
   Where a path lives: a file service (one that speaks fs/1) and the path
   inside it. Each namespace has its table (a process's namespace is a
   number, its parent's at spawn: mynos_namespace); a request changes or
   reads the caller's. Paths are absolute ("/home/user", "/"); a service's
   root is "" or one of its folders ("etc").

   The reply Ok and the value, or Error and a message starting with
   not_found, exists, denied or invalid. */
#define MOUNT_PROTOCOL "mount/1"
#define MOUNT_SERVICE  "mount"

#define MOUNT_MOUNT   0   /* (path:S,service:S,ro:B) -> U: path is the
                             service's root (one there before: replaced)   */
#define MOUNT_UMOUNT  1   /* (path:S) -> U: no longer mounted              */
#define MOUNT_BIND    2   /* (from:S,to:S,ro:B) -> U: to is what from is
                             (a service's folder: the disk's etc at /etc)  */
#define MOUNT_LIST    3   /* U -> L<(path:S,service:S,root:S,ro:B)>: the
                             caller's table                                */
#define MOUNT_RESOLVE 4   /* (path:S) -> (service:S,name:S,ro:B): where a
                             path lives, the path inside its service       */
#define MOUNT_UNSHARE 5   /* U -> I: the caller in a namespace of its own,
                             a copy of the one it had, its children too
                             from now on: its number                       */
#define MOUNT_CONFINE 6   /* (profile:S,vars:L<(name:S,value:S)>) -> I: the
                             caller in a confined namespace made from
                             /etc/profiles/PROFILE ($NAMEs from vars):
                             the file services let it reach its table only,
                             a mount or bind there asked of a person
                             (approvalsd) (mynos-ewyy.4)                   */
#define MOUNT_VIEW    7   /* (pid:I,service:S) -> (confined:B,
                             L<(root:S,ro:B,hidden:B)>): what pid's
                             namespace sees of the service                 */
#define MOUNT_PROFILE 8   /* (profile:S,vars) -> the table confine would
                             give (list's shape)                           */

#define MOUNT_SESSION 9   /* (home:S) -> I: the caller, a user's program
                             (mynos_user), in that user's session: a
                             namespace that all of them share, the system's
                             with home at /home/user. The system's itself for
                             user 0, and for the user whose home is there
                             (doc/decisions/users.md)                      */

/* a table's entries at most, and their names' length */
#define MOUNT_MAX      64
#define MOUNT_PATHMAX  256

#endif
