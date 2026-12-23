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

/* console/1, the protocol of the consoles: consoled (services/console,
   the text console) and each terminal window's console service
   (gui/terminal.ml, named by MYNOS_CONSOLE). Programs use them through
   libmynos (fds 0-2, termios, Ctrl-C); OCaml programs can speak it typed
   (module Console, mynos-lib/ocaml/console.mli, which defines it).

   Typed IPC (mynos_wire.h): a request is "console/1", its case and its
   arguments; the reply Ok and the value, or Error and a message. The
   client is the process at the other end of the channel (channelPeer): a
   raw mode belongs to it. */

#ifndef __MYNOS_CONSOLE_H__
#define __MYNOS_CONSOLE_H__

#define CONSOLE_SERVICE "console"
#define CONSOLE_PROTOCOL "console/1"

#define CONSOLE_READ       0 /* (max:I) -> S: up to max bytes of input ("":
                                end of file, or a VTIME timeout)           */
#define CONSOLE_MODE       1 /* (mode:I,vmin:I,vtime:I) -> U               */
#define CONSOLE_KEYMAP     2 /* (layout:I): a CONSOLE_LAYOUT_*, or -1 -> I:
                                the layout in use                          */
#define CONSOLE_WRITE      3 /* (data:S) -> U: output, to a terminal's
                                console service (MYNOS_CONSOLE)            */
#define CONSOLE_FOREGROUND 4 /* (pid:I): a program the caller started and
                                waits for (0: none) -> U. Ctrl-C ends it
                                and all it started, Ctrl-Z stops them,
                                unless the mode has CONSOLE_NOSIG. One that
                                is stopped goes on, with the mode it had.
                                -N: process group N, of the caller's
                                session (tcsetpgrp, groups.md): the keys'
                                signals are its processes', and it stays
                                in front; the terminal of one behind it
                                waits, stopped (SIGTTIN)                   */
#define CONSOLE_SIZE       5 /* () -> (cols:I,rows:I): the screen's size (a
                                terminal window's, as it is now)           */
#define CONSOLE_READY      6 /* () -> B: a Read would answer at once (input,
                                or its end, is waiting): poll and select   */
#define CONSOLE_FRONT      7 /* () -> I: who is in front, as Foreground was
                                told: a pid, -N for group N, 0 nobody
                                (tcgetpgrp)                                */
#define CONSOLE_LAYOUT_US 0
#define CONSOLE_LAYOUT_IT 1

/* mode bits (as termios ICANON and ECHO, which libmynos translates) */
#define CONSOLE_CANON 1  /* line editing: input comes by whole lines */
#define CONSOLE_ECHO  2  /* typed characters are shown */
#define CONSOLE_NOSIG 4  /* Ctrl-C, Ctrl-Z are characters, not an interrupt (termios
                            without ISIG: editors) */
#define CONSOLE_RELEASES 8 /* raw mode: key releases too, after the keys,
                            as kitty's keyboard protocol reports them:
                            ESC [ code ; 1:3 u for a character (code: the
                            Unicode code point its press sent: 13 Enter,
                            127 Backspace, 27 Escape), ESC [ 1 ; 1:3 A..D,
                            H, F for the arrows, Home, End (ESC [ 1 ; 2:3 A
                            with Shift, sent as ESC [ 1 ; 2 A), ESC [ n ; 1:3 ~
                            for the keys sent as ESC [ n ~ (displayd) */
#define CONSOLE_SCANCODES 16 /* raw mode: every key's scan codes too, pressed,
                            repeated and released, before what it types:
                            ESC [ > code k, code a byte of scan code set 1
                            (0x80 on its release; 0xE000 + the byte for
                            the grey keys, E0 before them), Shift, Ctrl and
                            Alt alone too (displayd: the windows that ask
                            for raw keys, mynos-qih6.6) */
#define CONSOLE_RAWOUT 32 /* output as written: LF moves down only (termios
                            without OPOST or ONLCR: GNU Emacs, curses).
                            Without it a terminal writes LF as CR LF, as a
                            tty's output processing would (MyNOS has none
                            between a program and its terminal). The
                            Terminal window's; the text console's LF is
                            CR LF always */

/* the screen (the kernel's terminal, VT100-like) */
#define CONSOLE_ROWS 25
#define CONSOLE_COLS 80

#endif
