/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program; if not, write to the Free Software
  Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.
*/

#include "trace.h"
#include "ipc.h"
#include "msg.h"
#include "port.h"
#include "channel.h"
#include "mem/dynalloc.h"
#include "mem/externalmem.h"
#include "mem/mem.h"
#include "process.h"
#include "kstat.h"
#include "kutils.h"
#include "sem.h"
#include "sched.h"
#include "fault.h"

void initIPC() {
  initPortTable();
  initChannelTable();
}

int32_t __OS_ipc_send(int32_t c, void * start, uint32_t size,
		      uint32_t flags) {
  uint32_t spage, tpage;  // start and terminal pages
  int32_t destpage;
  vaddr_t destpageaddr = 0;   /* (set where it is used: -O2 cannot tell) */
  msg_t * msg;
  vaddr_t uintstart = (vaddr_t)start;
  unichannel_t * channel;
  int32_t tmp;
  int32_t justSync = (start == NULL);

  // check if the channel exists
  if (getChannel(c) == NULL) return MYNOS_ERR_INVALID;

  // the message must be the sender's own memory
  if (!justSync && !__mem_userArea(start, size)) return MYNOS_ERR_INVALID;

  // check if this end is mine
  if (getMyReadChannel(c) == NULL) return MYNOS_ERR_DENY;

  // check if the channel is broken
  if (isChannelBroken(c)) return MYNOS_ERR_BROKEN;

  channel = getMyWriteChannel(c);

  /* the pages of the message: tpage is the page of its last byte (it was
     the page after the end: a message ending at a page boundary mapped one
     page more into the receiver, which never unmapped it) */
  spage = uintstart >> 12;
  tpage = size ? (uintstart + size - 1) >> 12 : spage;
  

  // use external page mapping only if the message is big enaugh or shared
  if (!justSync && ((size > MYNOS_SHORT_MESSAGE_SIZE) ||
		    (flags & MYNOS_IPC_SHARED))) {
    destpage =  __OS_mapPagesTo(channel->receiver, spage, tpage - spage + 1,
				flags);
    if (destpage < 0) return destpage;
    /* (widened before the shift: a page at or above 2 GB, the receiver's
       heap grown that far, overflowed the int, its address sign-extended
       to 0xFFFFFFFF8...: the receiver killed reading it) */
    destpageaddr = (vaddr_t)destpage << 12;
  }

  TRACE(TRACE_SEND, CURRPID, channel->receiver, TRACE_CHANNEL(c), size, 0,
	justSync ? NULL : start, size);
  msg = kmalloc(sizeof(msg_t));

  // set the msg->start field
  msg->isShort = 0;
  if (!justSync) {
    if ((size > MYNOS_SHORT_MESSAGE_SIZE) || (flags & MYNOS_IPC_SHARED))
      /* (its place in its page: less spage<<12, 32 bits wide, a message sent
	 from above 4 GB came to the receiver as many times 4 GB too far) */
      msg->start = (void*)(destpageaddr + (uintstart & 0xFFF));
    else {   // short message
      kmemcpy(msg->shortmsg, start, size);
      msg->start = msg->shortmsg;
      msg->isShort = 1;
    }
  } else
    msg->start = NULL;
  // set the msg->size field
  msg->size = size;

  if ((!justSync) && (flags & MYNOS_IPC_SHARED))
    msg->shared = 1;
  else
    msg->shared = 0;

  msg->sem = -1;

  tmp = insertMsgIntoChannel(channel, msg);
  if (tmp < 0) {
    kfree(msg);
    return tmp;
  }

  if (channel->sem == -1) {  // the receiver is not waiting
    process_descriptor_t * to = proc(channel->receiver);
    if (!(flags & MYNOS_IPC_NONBLOCK) && !(to && to->stopped)) {
      msg->sem = currThread->privSem;
      privP();
    }
  } else { // the receiver is waiting
    /* woken once: a receiver waiting with a timeout that the timer woke
       already (ready, not yet run) is not woken again. Two V's left its
       private semaphore at 1, and its next wait (a recv, a futex, a
       connect) returned at once, with nothing: displayd's heap
       corrupted, on four processors (mynos-btq.6). Whoever wakes it says
       so: sem back to -1 means a message came */
    if (!channel->timed || timerQueueExtractThread(channel->waiter) != NULL) {
      /* its sender will most often wait for an answer next: the
         receiver runs here then (sync_wake, sched.c: mynos-ccl7) */
      arch_cpu()->sync_wake = 1;
      KSTAT_WAKE(KSTAT_SEND, __OS_sem_V(channel->sem));
      arch_cpu()->sync_wake = 0;
    }
    channel->sem = -1;   // he's no longer waiting
  }

  return 0;
}

/* ---- a receive that a signal may end (MYNOS_IPC_INTR: doc/decisions/
   signals.md, "A thread waiting for a service", mynos-m3mx.13) ----

   On Linux a read that waits is cut short by a signal, nothing read; here
   the read is a request to a service, whose answer may already be on its
   way. So such a receive ends only while no answer is there, and its
   channel is freed in the same step, under the big lock: the service's
   answer, sent after, fails (MYNOS_ERR_BROKEN) and it keeps what it would
   have given (tmpfs gives a pipe's bytes back). A free by the program
   instead would come too late: freeChannel releases a sender that waits as
   if its message had been taken. */

extern int32_t __OS_ipc_freeChannel(int32_t c);
#ifdef ARCH_FAULT_DIVERT
int fault_handling(tss_t * t, vaddr_t sp);     /* fault.c: one record at a time */
#endif

static int32_t recv_given_up(int32_t c, unichannel_t * rc)
{
  UNLOCK_CHANNEL(rc);
  __OS_ipc_freeChannel(c);
  return MYNOS_ERR_INTR;
}

/* fault.c, a signal sent to thread t: if t waits in such a receive, its
   wait ends (the receive then gives up, unless an answer came first). 1 if
   so, or if the signal is to wait (t handles a record: one at a time) */
int ipcInterrupt(tss_t * t)
{
#ifdef ARCH_FAULT_DIVERT
  unichannel_t * rc = t->recvIntrAt;
  if (rc == NULL || !isReadEnd(t->recvIntrCh, rc) || rc->waiter != t ||
      rc->sem == -1 || t->recvIntr)
    return 0;
  if (fault_handling(t, t->futexUserSp)) return 1;
  /* (a timer that woke it already: it is on its way back, with nothing) */
  if (rc->timed && timerQueueExtractThread(t) == NULL) return 1;
  rc->sem = -1;
  t->recvIntr = 1;
  KSTAT_WAKE(KSTAT_RECV, privV(t));
  sched_wake_soon(t);
  return 1;
#else
  (void)t;
  return 0;
#endif
}

int32_t __OS_ipc_recv(int32_t c, mynos_msg_t * mmsg, 
		      void * shortmsg, uint32_t flags, uint32_t timeout) {
  unichannel_t * rc;
  msg_t * msg;
  int timeron = (timeout > 0);
  int intr = 0, held = 0;

  /* the kernel writes the message's description there: the receiver's
     own memory, not the kernel's */
  if ((mmsg && !__mem_userArea(mmsg, sizeof(mynos_msg_t))) ||
      (shortmsg && !__mem_userArea(shortmsg, MYNOS_SHORT_MESSAGE_SIZE)))
    return MYNOS_ERR_INVALID;

  // this end must be mine
  if (getChannel(c) == NULL) return MYNOS_ERR_INVALID;
  rc = getMyReadChannel(c);
  if (rc == NULL) return MYNOS_ERR_DENY;

  // check if the channel is locked
  if (rc->locked) return MYNOS_ERR_BUSY;

  // else lock it!
  LOCK_CHANNEL(rc);

#ifdef ARCH_FAULT_DIVERT
  /* (one that a signal may end, in a program that takes signals by thread:
     what libmynos held for it is for this receive, whatever it finds) */
  if ((flags & MYNOS_IPC_INTR) && processTable[currProcess]->sigByThread) {
    extern struct frame * current_frame;
    intr = 1;
    held = currThread->sigHeld;
    currThread->sigHeld = 0;
    currThread->futexUserSp = current_frame ? FRAME_SP(current_frame) : 0;
  }
#endif

  msg = nextMsg(rc);

  // if no more message then check if channel is broken, otw wait
  if (msg == NULL) {
    if (isChannelBroken(c)) { UNLOCK_CHANNEL(rc); return MYNOS_ERR_BROKEN; }
#ifdef ARCH_FAULT_DIVERT
    /* a signal for it already: sent on its way here and not handed yet
       (futexWait's case), or held by libmynos since its request began */
    if (intr && (held || (currThread->sigDivert &&
                          !fault_handling(currThread, currThread->futexUserSp))))
      return recv_given_up(c, rc);
#endif
    rc->sem = currThread->privSem;
    rc->waiter = currThread;
    rc->timed = timeron;
    if (intr) { currThread->recvIntrAt = rc; currThread->recvIntrCh = c; }
    
    // timer on?
    if (timeron)
      timerQueueInsert(currThread, timeout);

    privP();
    currThread->recvIntrAt = NULL;

    /* the channel freed while it waited (another thread of the process
       closed this end, then the other side its own, which woke it): rc is
       no longer ours, its block may be anything's by now. UNLOCK_CHANNEL's
       0 was written there: in the middle of another channel, or of a
       region of some process's memory (mynos-85zk.2.5) */
    if (!isReadEnd(c, rc)) { currThread->recvIntr = 0; return MYNOS_ERR_BROKEN; }

    /* a signal ended the wait (ipcInterrupt: no longer waiting, off the
       timer queue): the answer if it came meanwhile, else given up */
    if (currThread->recvIntr) {
      currThread->recvIntr = 0;
      msg = nextMsg(rc);
      if (msg == NULL) return recv_given_up(c, rc);
    } else {
    /* the timer woke it (no sender did: a sender sets sem to -1), so
       nothing came: no longer waiting. Else a sender took it off the
       timer queue already */
    if (timeron && rc->sem != -1) {
      timerQueueExtractThread(currThread);
      rc->sem = -1;
      UNLOCK_CHANNEL(rc);
      return MYNOS_ERR_EXPIRED;
    }

    msg = nextMsg(rc);
    }
  }

  if (msg == NULL) { UNLOCK_CHANNEL(rc); return MYNOS_ERR_BROKEN; }

  if (trace_on) {
    unichannel_t * other = getMyWriteChannel(c);
    trace_event(TRACE_RECV, CURRPID, other ? other->receiver : -1,
		TRACE_CHANNEL(c),
		msg->size, 0, NULL, 0);
  }

  // check if sender his waiting
  if (msg->sem != -1) {
    KSTAT_WAKE(KSTAT_RECV, __OS_sem_V(msg->sem));
  }

  /* the description into the receiver's memory: it may have waited, and
     another of its threads may have unmapped that memory meanwhile, so
     copied with copy_to_user, which fails instead of faulting */
  if (mmsg != NULL) {
    mynos_msg_t m;
    int bad = 0;
    m.isShort = 0;
    if (!(msg->isShort)) {
      m.start = msg->start;
    } else {
      if (shortmsg) {
	bad = copy_to_user(shortmsg, msg->shortmsg, msg->size) < 0;
	m.start = shortmsg;
	m.isShort = 1;
      } else
	m.start = NULL;
    }
    m.size = msg->size;
    if (bad || copy_to_user(mmsg, &m, sizeof m) < 0) {
      freeMsg(msg);
      UNLOCK_CHANNEL(rc);
      return MYNOS_ERR_INVALID;
    }
  }

  freeMsg(msg);

  // unlock the channel
  UNLOCK_CHANNEL(rc);

  return 0;
}


