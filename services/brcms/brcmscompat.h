/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* What Linux's headers give brcmsmac, bcma and the PHY code, for brcmsd
   (mynos-6k1h): the kernel's types and macros, its delays, memory, lists
   and printing; the bus's PCI device, DMA mappings and sk_buffs (each
   buffer one of brcmsd.c's DMA slots, so that its physical address is
   known); of mac80211 the structures and calls brcmsmac uses (the TX
   info in an sk_buff's cb, the RX status, the hardware's channel, the
   queues), brcmsd.c answering the calls that reach the station. One
   thread touches the chip (sta.c's): locks are none, atomics plain. The
   PC is little-endian, as the chip is: the byte orders' conversions are
   none. */

#ifndef BRCMSCOMPAT_H
#define BRCMSCOMPAT_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <stdarg.h>
#include <errno.h>
#include <limits.h>
#include <sys/types.h>

/* ---- types ---- */

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int8_t s8;
typedef int16_t s16;
typedef int32_t s32;
typedef int64_t s64;
typedef uint16_t __le16;
typedef uint32_t __le32;
typedef uint64_t __le64;
typedef uint16_t __be16;
typedef uint32_t __be32;
typedef uint64_t dma_addr_t;
typedef unsigned int uint;
typedef unsigned long ulong;
typedef unsigned int gfp_t;

/* ---- the compiler's ---- */

#define __packed            __attribute__((__packed__))
#define __aligned(n)        __attribute__((__aligned__(n)))
#define __printf(a, b)      __attribute__((format(printf, a, b)))
#define __iomem
#define __force
#define __init
#define __exit
#define __must_hold(x)
#define __maybe_unused      __attribute__((unused))
#define fallthrough         __attribute__((__fallthrough__))
#define likely(x)           (x)
#define unlikely(x)         (x)
#define READ_ONCE(x)        (*(const volatile __typeof__(x) *)&(x))
#define WRITE_ONCE(x, v)    (*(volatile __typeof__(x) *)&(x) = (v))
#define BUILD_BUG_ON(c)     ((void)sizeof(char[1 - 2 * !!(c)]))
#define EXPORT_SYMBOL(s)
#define EXPORT_SYMBOL_GPL(s)
#define MODULE_AUTHOR(s)
#define MODULE_DESCRIPTION(s)
#define MODULE_LICENSE(s)
#define MODULE_FIRMWARE(s)
#define KBUILD_MODNAME      "brcmsd"

/* ---- the kernel's macros ---- */

#define BIT(n)              (1UL << (n))
#define BIT_ULL(n)          (1ULL << (n))
#define ARRAY_SIZE(a)       (sizeof (a) / sizeof (a)[0])
#define container_of(p, type, member) ((type *)((char *)(p) - offsetof(type, member)))
#define min(a, b)           ((a) < (b) ? (a) : (b))
#define max(a, b)           ((a) > (b) ? (a) : (b))
#define min_t(t, a, b)      ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define max_t(t, a, b)      ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define clamp(v, lo, hi)    min(max(v, lo), hi)
#define clamp_t(t, v, lo, hi) min_t(t, max_t(t, v, lo), hi)
#define swap(a, b)          do { __typeof__(a) swap_t_ = (a); (a) = (b); (b) = swap_t_; } while (0)
#define roundup(x, y)       ((((x) + ((y) - 1)) / (y)) * (y))
#define DIV_ROUND_UP(n, d)  (((n) + (d) - 1) / (d))
#define IS_ALIGNED(x, a)    (((x) & ((__typeof__(x))(a) - 1)) == 0)
#define ALIGN(x, a)         (((x) + ((a) - 1)) & ~((__typeof__(x))(a) - 1))
#undef PAGE_SIZE                        /* (musl's limits.h has one) */
#define PAGE_SIZE           4096UL
#define MAX_ERRNO           4095
#define IS_ERR_VALUE(x)     ((unsigned long)(x) >= (unsigned long)-MAX_ERRNO)
#define U8_MAX              0xff
#define U16_MAX             0xffff
#define S8_MAX              127
#define S8_MIN              (-128)
#define S16_MAX             32767
#define S16_MIN             (-32768)
#define HZ                  1000

/* Linux's error numbers the C library does not have */
#ifndef ENOTSUPP
#define ENOTSUPP            524
#endif
#ifndef ERFKILL
#define ERFKILL             132
#endif

/* the byte orders (little-endian) */
#define cpu_to_le16(x)      ((u16)(x))
#define cpu_to_le32(x)      ((u32)(x))
#define cpu_to_le64(x)      ((u64)(x))
#define le16_to_cpu(x)      ((u16)(x))
#define le32_to_cpu(x)      ((u32)(x))
#define le64_to_cpu(x)      ((u64)(x))
#define cpu_to_be16(x)      ((u16)__builtin_bswap16((u16)(x)))
#define be16_to_cpu(x)      ((u16)__builtin_bswap16((u16)(x)))
#define cpu_to_be32(x)      ((u32)__builtin_bswap32((u32)(x)))
#define be32_to_cpu(x)      ((u32)__builtin_bswap32((u32)(x)))
#define le16_to_cpus(p)     do { } while (0)

static inline u16 get_unaligned_le16(const void * p)
{
  const u8 * b = (const u8 *)p;
  return (u16)(b[0] | b[1] << 8);
}

static inline u32 get_unaligned_le32(const void * p)
{
  const u8 * b = (const u8 *)p;
  return (u32)b[0] | (u32)b[1] << 8 | (u32)b[2] << 16 | (u32)b[3] << 24;
}

static inline void put_unaligned_le16(u16 v, void * p)
{
  u8 * b = (u8 *)p;
  b[0] = (u8)v;
  b[1] = (u8)(v >> 8);
}

static inline void put_unaligned_le32(u32 v, void * p)
{
  u8 * b = (u8 *)p;
  b[0] = (u8)v;
  b[1] = (u8)(v >> 8);
  b[2] = (u8)(v >> 16);
  b[3] = (u8)(v >> 24);
}

static inline unsigned int hweight8(unsigned int w) { return (unsigned int)__builtin_popcount(w & 0xff); }
static inline unsigned int hweight32(unsigned int w) { return (unsigned int)__builtin_popcount(w); }
static inline int fls(unsigned int x) { return x ? 32 - __builtin_clz(x) : 0; }
static inline int ffs_(unsigned int x) { return __builtin_ffs((int)x); }
static inline unsigned long int_sqrt(unsigned long x)
{
  unsigned long r = 0, b = 1UL << (sizeof(long) * 8 - 2);
  while (b > x) b >>= 2;
  while (b) {
    if (x >= r + b) { x -= r + b; r = (r >> 1) + b; }
    else r >>= 1;
    b >>= 2;
  }
  return r;
}

/* ---- the log (brcmsd.c's: into the system log or the record) ---- */

/* level: 0 an error, said; 1 a warning, said; 2 information, the
   record's; 3 debugging, the record's while the switch brcmsdebug is on */
void brcms_compat_log(int level, const char * fmt, ...) __attribute__((format(printf, 2, 3)));
/* a warning's place, said once each */
int brcms_compat_warn(const char * file, int line, const char * cond);

#define pr_err(fmt, ...)    brcms_compat_log(0, fmt, ##__VA_ARGS__)
#define pr_warn(fmt, ...)   brcms_compat_log(1, fmt, ##__VA_ARGS__)
#define pr_info(fmt, ...)   brcms_compat_log(2, fmt, ##__VA_ARGS__)
#define pr_debug(fmt, ...)  brcms_compat_log(3, fmt, ##__VA_ARGS__)
#define printk_once(fmt, ...) brcms_compat_log(0, fmt, ##__VA_ARGS__)
#define no_printk(fmt, ...) do { } while (0)
#define dev_err(d, fmt, ...)  ((void)(d), brcms_compat_log(0, fmt, ##__VA_ARGS__))
#define dev_warn(d, fmt, ...) ((void)(d), brcms_compat_log(1, fmt, ##__VA_ARGS__))
#define dev_info(d, fmt, ...) ((void)(d), brcms_compat_log(2, fmt, ##__VA_ARGS__))
#define dev_dbg(d, fmt, ...)  ((void)(d), brcms_compat_log(3, fmt, ##__VA_ARGS__))
#define wiphy_err(w, fmt, ...) ((void)(w), brcms_compat_log(0, fmt, ##__VA_ARGS__))
#define wiphy_warn(w, fmt, ...) ((void)(w), brcms_compat_log(1, fmt, ##__VA_ARGS__))

#define WARN_ON(c)          ({ int warn_c_ = !!(c); if (warn_c_) brcms_compat_warn(__FILE__, __LINE__, #c); warn_c_; })
#define WARN_ON_ONCE(c)     WARN_ON(c)
#define WARN(c, fmt, ...)   ({ int warn_c_ = !!(c); if (warn_c_) { brcms_compat_warn(__FILE__, __LINE__, #c); brcms_compat_log(1, fmt, ##__VA_ARGS__); } warn_c_; })
#define BUG_ON(c)           WARN_ON(c)
#define WARN_ONCE(c, fmt, ...) WARN(c, fmt, ##__VA_ARGS__)

/* ---- time ---- */

long long brcms_compat_now_us(void);
void brcms_compat_udelay(unsigned long us);
#define udelay(us)          brcms_compat_udelay((unsigned long)(us))
#define ndelay(ns)          brcms_compat_udelay(1)
#define mdelay(ms)          brcms_compat_udelay((unsigned long)(ms) * 1000UL)
#define msleep(ms)          brcms_compat_udelay((unsigned long)(ms) * 1000UL)
#define usleep_range(a, b)  brcms_compat_udelay((unsigned long)(a))
#define cpu_relax()         do { } while (0)
#define jiffies             ((unsigned long)(brcms_compat_now_us() / 1000))
#define time_after_eq(a, b) ((long)((a) - (b)) >= 0)
#define time_after(a, b)    ((long)((b) - (a)) < 0)
#define msecs_to_jiffies(m) ((unsigned long)(m))
#define jiffies_to_msecs(j) ((unsigned int)(j))

/* ---- memory ---- */

#define GFP_ATOMIC          0
#define GFP_KERNEL          0
static inline void * kzalloc(size_t n, gfp_t f) { (void)f; return calloc(1, n ? n : 1); }
static inline void * kmalloc(size_t n, gfp_t f) { (void)f; return malloc(n ? n : 1); }
static inline void * kcalloc(size_t k, size_t n, gfp_t f) { (void)f; return calloc(k ? k : 1, n ? n : 1); }
static inline void kfree(const void * p) { free((void *)p); }
static inline void kvfree(const void * p) { free((void *)p); }
static inline void * kvmemdup(const void * s, size_t n, gfp_t f)
{
  void * p = malloc(n ? n : 1);
  (void)f;
  if (p) memcpy(p, s, n);
  return p;
}
/* (Linux 7.5's typed allocations) */
#define kzalloc_obj(x, ...)     ((__typeof__(x) *)kzalloc(sizeof(x), 0))
#define kzalloc_objs(t, n, ...) ((t *)kcalloc((n), sizeof(t), 0))
#define kmalloc_objs(t, n, ...) ((t *)kcalloc((n), sizeof(t), 0))

static inline ssize_t strscpy(char * d, const char * s, size_t n)
{
  size_t l = strlen(s);
  if (!n) return -E2BIG;
  if (l >= n) { memcpy(d, s, n - 1); d[n - 1] = 0; return -E2BIG; }
  memcpy(d, s, l + 1);
  return (ssize_t)l;
}

/* ---- locks and atomics: one thread ---- */

typedef struct { int unused; } spinlock_t;
struct mutex { int unused; };
typedef struct { int counter; } atomic_t;
#define spin_lock_init(l)               do { } while (0)
#define spin_lock(l)                    do { } while (0)
#define spin_unlock(l)                  do { } while (0)
#define spin_lock_bh(l)                 do { } while (0)
#define spin_unlock_bh(l)               do { } while (0)
#define spin_lock_irqsave(l, f)         do { (void)(f); } while (0)
#define spin_unlock_irqrestore(l, f)    do { (void)(f); } while (0)
#define atomic_read(a)                  ((a)->counter)
#define atomic_set(a, v)                ((a)->counter = (v))
#define atomic_inc(a)                   ((a)->counter++)
#define atomic_dec(a)                   ((a)->counter--)

/* ---- lists (the kernel's, as list.h has them) ---- */

struct list_head {
  struct list_head * next, * prev;
};

static inline void INIT_LIST_HEAD(struct list_head * l) { l->next = l->prev = l; }
static inline void list_add_tail(struct list_head * n, struct list_head * h)
{
  n->prev = h->prev;
  n->next = h;
  h->prev->next = n;
  h->prev = n;
}
static inline void list_del(struct list_head * e)
{
  e->prev->next = e->next;
  e->next->prev = e->prev;
  e->next = e->prev = e;
}
#define list_entry(p, type, member) container_of(p, type, member)
#define list_for_each_entry(pos, head, member) \
  for (pos = list_entry((head)->next, __typeof__(*pos), member); &pos->member != (head); \
       pos = list_entry(pos->member.next, __typeof__(*pos), member))
#define list_for_each_entry_reverse(pos, head, member) \
  for (pos = list_entry((head)->prev, __typeof__(*pos), member); &pos->member != (head); \
       pos = list_entry(pos->member.prev, __typeof__(*pos), member))
#define list_for_each_entry_safe(pos, n, head, member) \
  for (pos = list_entry((head)->next, __typeof__(*pos), member), \
       n = list_entry(pos->member.next, __typeof__(*pos), member); &pos->member != (head); \
       pos = n, n = list_entry(n->member.next, __typeof__(*n), member))

/* ---- devices ---- */

struct device { int unused; };
struct device_driver { const char * name; };
struct module;
struct platform_device;
struct software_node;
#define THIS_MODULE NULL

/* the card on PCI (brcmsd.c's: wpci's) */
struct pci_dev {
  u16 vendor, device, subsystem_vendor, subsystem_device;
  u8 revision;
  unsigned int irq;
  int bus, devfn_dev, devfn_fn;          /* MyNOS: where */
  int pcie;
};
int pci_read_config_dword(struct pci_dev * d, int where, u32 * val);
int pci_write_config_dword(struct pci_dev * d, int where, u32 val);
static inline bool pci_is_pcie(struct pci_dev * d) { return d->pcie; }
#define PCI_VENDOR_ID_BROADCOM 0x14e4
#define PCI_VENDOR_ID 0x00

/* MMIO (BAR0 mapped; brcmsd.c counts the accesses past it) */
static inline u8 ioread8(const volatile void * a) { return *(const volatile u8 *)a; }
static inline u16 ioread16(const volatile void * a) { return *(const volatile u16 *)a; }
static inline u32 ioread32(const volatile void * a) { return *(const volatile u32 *)a; }
static inline void iowrite8(u8 v, volatile void * a) { *(volatile u8 *)a = v; }
static inline void iowrite16(u16 v, volatile void * a) { *(volatile u16 *)a = v; }
static inline void iowrite32(u32 v, volatile void * a) { *(volatile u32 *)a = v; }
#define readl(a)            ioread32(a)
/* (a SoC's: never here) */
#define ioremap(a, n)       ((void *)0)
#define iounmap(p)          do { (void)(p); } while (0)
#define writel(v, a)        iowrite32(v, a)

/* ---- DMA: coherent memory and the sk_buffs' slots, brcmsd.c's ---- */

enum dma_data_direction { DMA_BIDIRECTIONAL = 0, DMA_TO_DEVICE = 1, DMA_FROM_DEVICE = 2 };
void * dma_alloc_coherent(struct device * d, size_t size, dma_addr_t * pa, gfp_t f);
void dma_free_coherent(struct device * d, size_t size, void * va, dma_addr_t pa);
dma_addr_t dma_map_single(struct device * d, void * va, size_t size, enum dma_data_direction dir);
#define dma_unmap_single(d, pa, size, dir) do { (void)(d); (void)(pa); (void)(size); } while (0)
#define dma_mapping_error(d, pa) ((pa) == 0)
#define DMA_BIT_MASK(n) (((n) == 64) ? ~0ULL : ((1ULL << (n)) - 1))

/* ---- sk_buffs: each buffer a DMA slot of BRCMS_SKB_SLOT bytes ---- */

#define BRCMS_SKB_SLOT 4096

struct sk_buff {
  struct sk_buff * next, * prev;
  unsigned char * head, * data, * end;
  unsigned int len;
  u32 priority;
  u16 queue_mapping;
  dma_addr_t head_pa;                   /* MyNOS: the slot's physical address */
  int slot;                             /* MyNOS: its index, -1 none */
  int mynos_kind, mynos_rate;           /* MyNOS: sta.c's frame kind and rate (TX) */
  long long mynos_t;                    /* MyNOS: when given (TX) */
  char cb[96] __aligned(8);
};

struct sk_buff_head {
  struct sk_buff * next, * prev;
  u32 qlen;
};

struct sk_buff * dev_alloc_skb(unsigned int len);
void dev_kfree_skb_any(struct sk_buff * skb);
#define kfree_skb(s)        dev_kfree_skb_any(s)
#define dev_kfree_skb(s)    dev_kfree_skb_any(s)
#define NET_SKB_PAD         64

static inline unsigned char * skb_tail_pointer(const struct sk_buff * s) { return s->data + s->len; }
static inline unsigned char * skb_put(struct sk_buff * s, unsigned int n)
{
  unsigned char * t = s->data + s->len;
  s->len += n;
  return t;
}
static inline unsigned char * skb_push(struct sk_buff * s, unsigned int n)
{
  s->data -= n;
  s->len += n;
  return s->data;
}
static inline unsigned char * skb_pull(struct sk_buff * s, unsigned int n)
{
  if (n > s->len) return NULL;
  s->data += n;
  s->len -= n;
  return s->data;
}
static inline void skb_reserve(struct sk_buff * s, int n) { s->data += n; }
static inline void __skb_trim(struct sk_buff * s, unsigned int n) { s->len = n; }
static inline void skb_trim(struct sk_buff * s, unsigned int n) { if (s->len > n) s->len = n; }
static inline unsigned int skb_headroom(const struct sk_buff * s) { return (unsigned int)(s->data - s->head); }
static inline int skb_tailroom(const struct sk_buff * s) { return (int)(s->end - (s->data + s->len)); }
static inline u16 skb_get_queue_mapping(const struct sk_buff * s) { return s->queue_mapping; }
static inline void skb_set_queue_mapping(struct sk_buff * s, u16 q) { s->queue_mapping = q; }

/* (the links through a struct of the two pointers each begins with: a
   list's head and its buffers alike) */
struct sk_buff_list {
  struct sk_buff * next, * prev;
};
#define SKB_LINK(p) ((struct sk_buff_list *)(void *)(p))
#define SKB_HEAD(l) ((struct sk_buff *)(void *)(l))

static inline void skb_queue_head_init(struct sk_buff_head * l)
{
  l->next = l->prev = SKB_HEAD(l);
  l->qlen = 0;
}
#define __skb_queue_head_init(l) skb_queue_head_init(l)
static inline u32 skb_queue_len(const struct sk_buff_head * l) { return l->qlen; }
static inline bool skb_queue_empty(const struct sk_buff_head * l) { return l->next == (const struct sk_buff *)(const void *)l; }
static inline void __skb_insert(struct sk_buff * n, struct sk_buff * prev, struct sk_buff * next, struct sk_buff_head * l)
{
  SKB_LINK(n)->next = next;
  SKB_LINK(n)->prev = prev;
  SKB_LINK(next)->prev = n;
  SKB_LINK(prev)->next = n;
  l->qlen++;
}
static inline void skb_queue_tail(struct sk_buff_head * l, struct sk_buff * n) { __skb_insert(n, l->prev, SKB_HEAD(l), l); }
static inline void skb_queue_head(struct sk_buff_head * l, struct sk_buff * n) { __skb_insert(n, SKB_HEAD(l), l->next, l); }
#define __skb_queue_tail(l, n) skb_queue_tail(l, n)
#define __skb_queue_head(l, n) skb_queue_head(l, n)
static inline void skb_unlink(struct sk_buff * s, struct sk_buff_head * l)
{
  struct sk_buff * next = s->next, * prev = s->prev;
  l->qlen--;
  s->next = s->prev = NULL;
  SKB_LINK(next)->prev = prev;
  SKB_LINK(prev)->next = next;
}
#define __skb_unlink(s, l) skb_unlink(s, l)
static inline struct sk_buff * skb_peek(const struct sk_buff_head * l)
{
  struct sk_buff * s = l->next;
  return s == (const struct sk_buff *)(const void *)l ? NULL : s;
}
static inline struct sk_buff * skb_peek_tail(const struct sk_buff_head * l)
{
  struct sk_buff * s = l->prev;
  return s == (const struct sk_buff *)(const void *)l ? NULL : s;
}
static inline struct sk_buff * skb_dequeue(struct sk_buff_head * l)
{
  struct sk_buff * s = skb_peek(l);
  if (s) skb_unlink(s, l);
  return s;
}
static inline struct sk_buff * skb_dequeue_tail(struct sk_buff_head * l)
{
  struct sk_buff * s = skb_peek_tail(l);
  if (s) skb_unlink(s, l);
  return s;
}
#define __skb_dequeue(l) skb_dequeue(l)
#define __skb_dequeue_tail(l) skb_dequeue_tail(l)
static inline void skb_queue_splice_tail(struct sk_buff_head * from, struct sk_buff_head * to)
{
  struct sk_buff * s;
  while ((s = skb_dequeue(from)) != NULL) skb_queue_tail(to, s);
}
#define skb_queue_walk(q, s) \
  for (s = (q)->next; s != SKB_HEAD(q); s = s->next)
#define skb_queue_walk_safe(q, s, tmp) \
  for (s = (q)->next, tmp = SKB_LINK(s)->next; s != SKB_HEAD(q); s = tmp, tmp = SKB_LINK(s)->next)

/* a firmware file read (request_firmware's) */
struct firmware {
  size_t size;
  const u8 * data;
};

/* ---- networking ---- */

#define ETH_ALEN 6
#define ETH_HLEN 14
#define ETH_P_PAE 0x888E
static inline bool is_zero_ether_addr(const u8 * a) { return !(a[0] | a[1] | a[2] | a[3] | a[4] | a[5]); }
static inline bool is_multicast_ether_addr(const u8 * a) { return a[0] & 1; }
static inline bool is_broadcast_ether_addr(const u8 * a) { return (a[0] & a[1] & a[2] & a[3] & a[4] & a[5]) == 0xff; }
static inline bool is_valid_ether_addr(const u8 * a) { return !is_multicast_ether_addr(a) && !is_zero_ether_addr(a); }
static inline void eth_zero_addr(u8 * a) { memset(a, 0, ETH_ALEN); }
static inline bool ether_addr_equal(const u8 * a, const u8 * b) { return !memcmp(a, b, ETH_ALEN); }
static inline const char * str_true_false(bool v) { return v ? "true" : "false"; }

/* ---- 802.11 (what ieee80211.h gives brcmsmac) ---- */

#define IEEE80211_FCTL_FTYPE        0x000c
#define IEEE80211_FCTL_STYPE        0x00f0
#define IEEE80211_FCTL_TODS         0x0100
#define IEEE80211_FCTL_FROMDS       0x0200
#define IEEE80211_FCTL_MOREFRAGS    0x0400
#define IEEE80211_FCTL_RETRY        0x0800
#define IEEE80211_FCTL_PM           0x1000
#define IEEE80211_FCTL_MOREDATA     0x2000
#define IEEE80211_FCTL_PROTECTED    0x4000
#define IEEE80211_FTYPE_MGMT        0x0000
#define IEEE80211_FTYPE_CTL         0x0004
#define IEEE80211_FTYPE_DATA        0x0008
#define IEEE80211_STYPE_ASSOC_REQ   0x0000
#define IEEE80211_STYPE_PROBE_REQ   0x0040
#define IEEE80211_STYPE_PROBE_RESP  0x0050
#define IEEE80211_STYPE_BEACON      0x0080
#define IEEE80211_STYPE_BACK_REQ    0x0080
#define IEEE80211_STYPE_BACK        0x0090
#define IEEE80211_STYPE_PSPOLL      0x00A0
#define IEEE80211_STYPE_RTS         0x00B0
#define IEEE80211_STYPE_CTS         0x00C0
#define IEEE80211_STYPE_ACK         0x00D0
#define IEEE80211_STYPE_QOS_DATA    0x0080
#define IEEE80211_SCTL_FRAG         0x000F
#define IEEE80211_SCTL_SEQ          0xFFF0
#define IEEE80211_QOS_CTL_TID_MASK  0x000f
#define IEEE80211_MAX_SSID_LEN      32
#define IEEE80211_NUM_ACS           4
#define IEEE80211_NUM_TIDS          16
#define WLAN_PMKID_LEN              16
#define WLAN_MAX_KEY_LEN            32
#define FCS_LEN                     4

enum ieee80211_ac_numbers { IEEE80211_AC_VO = 0, IEEE80211_AC_VI = 1, IEEE80211_AC_BE = 2, IEEE80211_AC_BK = 3 };

struct ieee80211_hdr {
  __le16 frame_control;
  __le16 duration_id;
  u8 addr1[ETH_ALEN];
  u8 addr2[ETH_ALEN];
  u8 addr3[ETH_ALEN];
  __le16 seq_ctrl;
  u8 addr4[ETH_ALEN];
} __packed __aligned(2);

struct ieee80211_rts {
  __le16 frame_control;
  __le16 duration;
  u8 ra[ETH_ALEN];
  u8 ta[ETH_ALEN];
} __packed __aligned(2);

struct ieee80211_cts {
  __le16 frame_control;
  __le16 duration;
  u8 ra[ETH_ALEN];
} __packed __aligned(2);

static inline bool ieee80211_is_data(__le16 fc) { return (fc & IEEE80211_FCTL_FTYPE) == IEEE80211_FTYPE_DATA; }
static inline bool ieee80211_is_mgmt(__le16 fc) { return (fc & IEEE80211_FCTL_FTYPE) == IEEE80211_FTYPE_MGMT; }
static inline bool ieee80211_is_ctl(__le16 fc) { return (fc & IEEE80211_FCTL_FTYPE) == IEEE80211_FTYPE_CTL; }
static inline bool ieee80211_is_data_qos(__le16 fc) { return (fc & (IEEE80211_FCTL_FTYPE | IEEE80211_STYPE_QOS_DATA)) == (IEEE80211_FTYPE_DATA | IEEE80211_STYPE_QOS_DATA); }
static inline bool ieee80211_is_beacon(__le16 fc) { return (fc & (IEEE80211_FCTL_FTYPE | IEEE80211_FCTL_STYPE)) == (IEEE80211_FTYPE_MGMT | IEEE80211_STYPE_BEACON); }
static inline bool ieee80211_is_probe_resp(__le16 fc) { return (fc & (IEEE80211_FCTL_FTYPE | IEEE80211_FCTL_STYPE)) == (IEEE80211_FTYPE_MGMT | IEEE80211_STYPE_PROBE_RESP); }
static inline bool ieee80211_is_pspoll(__le16 fc) { return (fc & (IEEE80211_FCTL_FTYPE | IEEE80211_FCTL_STYPE)) == (IEEE80211_FTYPE_CTL | IEEE80211_STYPE_PSPOLL); }
static inline bool ieee80211_is_rts(__le16 fc) { return (fc & (IEEE80211_FCTL_FTYPE | IEEE80211_FCTL_STYPE)) == (IEEE80211_FTYPE_CTL | IEEE80211_STYPE_RTS); }
static inline bool ieee80211_is_cts(__le16 fc) { return (fc & (IEEE80211_FCTL_FTYPE | IEEE80211_FCTL_STYPE)) == (IEEE80211_FTYPE_CTL | IEEE80211_STYPE_CTS); }
static inline bool ieee80211_has_morefrags(__le16 fc) { return (fc & IEEE80211_FCTL_MOREFRAGS) != 0; }
static inline u8 * ieee80211_get_qos_ctl(struct ieee80211_hdr * h)
{
  if ((h->frame_control & (IEEE80211_FCTL_TODS | IEEE80211_FCTL_FROMDS)) == (IEEE80211_FCTL_TODS | IEEE80211_FCTL_FROMDS))
    return (u8 *)h + 30;
  return (u8 *)h + 24;
}

/* HT */
#define IEEE80211_HT_CAP_LDPC_CODING        0x0001
#define IEEE80211_HT_CAP_SUP_WIDTH_20_40    0x0002
#define IEEE80211_HT_CAP_SM_PS              0x000C
#define IEEE80211_HT_CAP_GRN_FLD            0x0010
#define IEEE80211_HT_CAP_SGI_20             0x0020
#define IEEE80211_HT_CAP_SGI_40             0x0040
#define IEEE80211_HT_CAP_TX_STBC            0x0080
#define IEEE80211_HT_CAP_RX_STBC            0x0300
#define IEEE80211_HT_CAP_40MHZ_INTOLERANT   0x4000
#define IEEE80211_HT_MCS_TX_DEFINED         0x01
#define IEEE80211_HT_MCS_MASK_LEN           10
#define IEEE80211_HT_MAX_AMPDU_FACTOR       13
#define IEEE80211_HT_OP_MODE_PROTECTION     0x0003
#define IEEE80211_HT_OP_MODE_NON_GF_STA_PRSNT 0x0004
#define IEEE80211_HT_OP_MODE_NON_HT_STA_PRSNT 0x0010
enum ieee80211_max_ampdu_length_exp {
  IEEE80211_HT_MAX_AMPDU_8K = 0, IEEE80211_HT_MAX_AMPDU_16K = 1, IEEE80211_HT_MAX_AMPDU_32K = 2, IEEE80211_HT_MAX_AMPDU_64K = 3
};
#define IEEE80211_HT_AMPDU_PARM_FACTOR      0x03
#define IEEE80211_HT_AMPDU_PARM_DENSITY     0x1C
#define IEEE80211_HT_AMPDU_PARM_DENSITY_SHIFT 2

struct ieee80211_mcs_info {
  u8 rx_mask[IEEE80211_HT_MCS_MASK_LEN];
  __le16 rx_highest;
  u8 tx_params;
  u8 reserved[3];
} __packed;

struct ieee80211_sta_ht_cap {
  u16 cap;
  bool ht_supported;
  u8 ampdu_factor;
  u8 ampdu_density;
  struct ieee80211_mcs_info mcs;
};

/* ---- cfg80211 and mac80211 (what brcmsmac uses of them) ---- */

enum nl80211_band { NL80211_BAND_2GHZ = 0, NL80211_BAND_5GHZ = 1, NUM_NL80211_BANDS = 2 };
enum nl80211_chan_width { NL80211_CHAN_WIDTH_20_NOHT = 0, NL80211_CHAN_WIDTH_20 = 1, NL80211_CHAN_WIDTH_40 = 2 };

#define IEEE80211_CHAN_DISABLED      0x00000001
#define IEEE80211_CHAN_NO_IR         0x00000002
#define IEEE80211_CHAN_RADAR         0x00000008
#define IEEE80211_CHAN_NO_HT40PLUS   0x00000010
#define IEEE80211_CHAN_NO_HT40MINUS  0x00000020
#define IEEE80211_CHAN_NO_OFDM       0x00000040
#define IEEE80211_RATE_SHORT_PREAMBLE 0x0001

struct ieee80211_channel {
  enum nl80211_band band;
  u32 center_freq;
  u16 hw_value;
  u32 flags;
  int max_antenna_gain;
  int max_power;
};

struct ieee80211_rate {
  u32 flags;
  u16 bitrate;
  u16 hw_value;
};

struct ieee80211_supported_band {
  struct ieee80211_channel * channels;
  struct ieee80211_rate * bitrates;
  enum nl80211_band band;
  int n_channels;
  int n_bitrates;
  struct ieee80211_sta_ht_cap ht_cap;
};

struct wiphy {
  struct ieee80211_supported_band * bands[NUM_NL80211_BANDS];
  char fw_version[32];
  u32 hw_version;
};

struct cfg80211_chan_def {
  struct ieee80211_channel * chan;
  enum nl80211_chan_width width;
};

struct ieee80211_conf {
  struct cfg80211_chan_def chandef;
  int power_level;
};

struct ieee80211_hw {
  struct ieee80211_conf conf;
  struct wiphy * wiphy;
  void * priv;
  int queues;
  u8 max_rates;
  unsigned int extra_tx_headroom;
  unsigned long queue_stopped;           /* MyNOS: each AC's bit */
};

struct ieee80211_vif;
struct ieee80211_sta {
  u8 addr[ETH_ALEN];
  struct { struct ieee80211_sta_ht_cap ht_cap; } deflink;
};

struct ieee80211_tx_queue_params {
  u16 txop;
  u16 cw_min;
  u16 cw_max;
  u8 aifs;
  bool acm;
  bool uapsd;
};

#define IEEE80211_TX_MAX_RATES  4

enum mac80211_tx_info_flags {
  IEEE80211_TX_CTL_REQ_TX_STATUS = BIT(0),
  IEEE80211_TX_CTL_ASSIGN_SEQ = BIT(1),
  IEEE80211_TX_CTL_NO_ACK = BIT(2),
  IEEE80211_TX_CTL_CLEAR_PS_FILT = BIT(3),
  IEEE80211_TX_CTL_FIRST_FRAGMENT = BIT(4),
  IEEE80211_TX_CTL_SEND_AFTER_DTIM = BIT(5),
  IEEE80211_TX_CTL_AMPDU = BIT(6),
  IEEE80211_TX_CTL_INJECTED = BIT(7),
  IEEE80211_TX_STAT_TX_FILTERED = BIT(8),
  IEEE80211_TX_STAT_ACK = BIT(9),
  IEEE80211_TX_STAT_AMPDU = BIT(10),
  IEEE80211_TX_STAT_AMPDU_NO_BACK = BIT(11),
};

enum mac80211_rate_control_flags {
  IEEE80211_TX_RC_USE_RTS_CTS = BIT(0),
  IEEE80211_TX_RC_USE_CTS_PROTECT = BIT(1),
  IEEE80211_TX_RC_USE_SHORT_PREAMBLE = BIT(2),
  IEEE80211_TX_RC_MCS = BIT(3),
  IEEE80211_TX_RC_GREEN_FIELD = BIT(4),
  IEEE80211_TX_RC_40_MHZ_WIDTH = BIT(5),
  IEEE80211_TX_RC_DUP_DATA = BIT(6),
  IEEE80211_TX_RC_SHORT_GI = BIT(7),
};

struct ieee80211_tx_rate {
  s8 idx;
  u16 count:5,
      flags:11;
} __packed;

struct ieee80211_tx_info {
  u32 flags;
  u32 band;
  union {
    struct {
      struct ieee80211_tx_rate rates[IEEE80211_TX_MAX_RATES];
      s8 rts_cts_rate_idx;
    } control;
    struct {
      struct ieee80211_tx_rate rates[IEEE80211_TX_MAX_RATES];
      s32 ack_signal;
      u8 ampdu_ack_len;
      u8 ampdu_len;
      u8 antenna;
    } status;
  };
  void * rate_driver_data[2];
};

#define IEEE80211_SKB_CB(skb) ((struct ieee80211_tx_info *)(skb)->cb)
static inline void ieee80211_tx_info_clear_status(struct ieee80211_tx_info * info)
{
  int i;
  for (i = 0; i < IEEE80211_TX_MAX_RATES; i++) info->status.rates[i].count = 0;
  info->status.ack_signal = 0;
  info->status.ampdu_ack_len = info->status.ampdu_len = 0;
  info->flags &= ~(u32)(IEEE80211_TX_STAT_ACK | IEEE80211_TX_STAT_AMPDU | IEEE80211_TX_STAT_AMPDU_NO_BACK | IEEE80211_TX_STAT_TX_FILTERED);
}

enum mac80211_rx_flags {
  RX_FLAG_MMIC_ERROR = BIT(0),
  RX_FLAG_DECRYPTED = BIT(1),
  RX_FLAG_MACTIME_START = BIT(2),
  RX_FLAG_FAILED_FCS_CRC = BIT(3),
  RX_FLAG_FAILED_PLCP_CRC = BIT(4),
};
enum mac80211_rx_encoding { RX_ENC_LEGACY = 0, RX_ENC_HT = 1 };
#define RX_ENC_FLAG_SHORTPRE BIT(0)
#define RX_ENC_FLAG_SHORT_GI BIT(2)
enum rate_info_bw { RATE_INFO_BW_20 = 0, RATE_INFO_BW_5, RATE_INFO_BW_10, RATE_INFO_BW_40 };

struct ieee80211_rx_status {
  u64 mactime;
  u32 flag;
  u16 freq;
  u8 enc_flags;
  u8 encoding;
  u8 bw;
  u8 rate_idx;
  u8 antenna;
  s8 signal;
  enum nl80211_band band;
};
#define IEEE80211_SKB_RXCB(skb) ((struct ieee80211_rx_status *)(skb)->cb)

/* cfg80211's regulatory rules (channel.c's world domain) */
#define NL80211_RRF_NO_OFDM  BIT(0)
#define NL80211_RRF_DFS      BIT(4)
#define NL80211_RRF_NO_IR    BIT(7)
#define MHZ_TO_KHZ(f)        ((f) * 1000)
#define DBI_TO_MBI(g)        ((g) * 100)
#define DBM_TO_MBM(g)        ((g) * 100)
struct ieee80211_freq_range { u32 start_freq_khz, end_freq_khz, max_bandwidth_khz; };
struct ieee80211_power_rule { u32 max_antenna_gain, max_eirp; };
struct ieee80211_reg_rule {
  struct ieee80211_freq_range freq_range;
  struct ieee80211_power_rule power_rule;
  u32 flags;
};
struct ieee80211_regdomain {
  u32 n_reg_rules;
  char alpha2[3];
  struct ieee80211_reg_rule reg_rules[8];
};
#define REG_RULE(start, end, bw, gain, eirp, reg_flags) { \
  .freq_range.start_freq_khz = MHZ_TO_KHZ(start), .freq_range.end_freq_khz = MHZ_TO_KHZ(end), \
  .freq_range.max_bandwidth_khz = MHZ_TO_KHZ(bw), .power_rule.max_antenna_gain = DBI_TO_MBI(gain), \
  .power_rule.max_eirp = DBM_TO_MBM(eirp), .flags = reg_flags, }

/* the receive filter's flags (FIF_*) */
#define FIF_ALLMULTI            BIT(1)
#define FIF_FCSFAIL             BIT(2)
#define FIF_PLCPFAIL            BIT(3)
#define FIF_BCN_PRBRESP_PROMISC BIT(4)
#define FIF_CONTROL             BIT(5)
#define FIF_OTHER_BSS           BIT(6)
#define FIF_PSPOLL              BIT(7)

static inline int ieee80211_channel_to_frequency(int chan, enum nl80211_band band)
{
  if (band == NL80211_BAND_5GHZ) return 5000 + 5 * chan;
  if (chan == 14) return 2484;
  return chan < 14 ? 2407 + 5 * chan : 0;
}

/* brcmsd.c's: the frames to sta.c, the queues */
void ieee80211_rx_irqsafe(struct ieee80211_hw * hw, struct sk_buff * skb);
void ieee80211_tx_status_irqsafe(struct ieee80211_hw * hw, struct sk_buff * skb);
static inline bool ieee80211_queue_stopped(struct ieee80211_hw * hw, int q) { return (hw->queue_stopped >> q) & 1; }
static inline void ieee80211_stop_queue(struct ieee80211_hw * hw, int q) { hw->queue_stopped |= 1UL << q; }
static inline void ieee80211_wake_queue(struct ieee80211_hw * hw, int q) { hw->queue_stopped &= ~(1UL << q); }
static inline struct ieee80211_rate * ieee80211_get_tx_rate(const struct ieee80211_hw * hw, const struct ieee80211_tx_info * c)
{
  if (c->control.rates[0].idx < 0) return NULL;
  return &hw->wiphy->bands[c->band]->bitrates[c->control.rates[0].idx];
}

/* the tracing points: none */
#define trace_brcms_macintstatus(...) do { } while (0)
#define trace_brcms_txstatus(...) do { } while (0)
#define trace_brcms_txdesc(...) do { } while (0)
#define trace_brcms_ampdu_session(...) do { } while (0)
#define trace_brcms_dpc(...) do { } while (0)
#define trace_brcms_timer(...) do { } while (0)

/* the cores' IDs (Linux's device-id/bcma.h) */
struct bcma_device_id {
  u16 manuf;
  u16 id;
  u8 rev;
  u8 class;
} __attribute__((packed, aligned(2)));
#define BCMA_CORE(_manuf, _id, _rev, _class) { .manuf = _manuf, .id = _id, .rev = _rev, .class = _class, }
#define BCMA_ANY_MANUF 0xFFFF
#define BCMA_ANY_ID 0xFFFF
#define BCMA_ANY_REV 0xFF
#define BCMA_ANY_CLASS 0xFF

/* bcma's build options brcmsd needs */
#define CONFIG_BCMA_HOST_PCI 1
#define CONFIG_BCMA_DRIVER_PCI 1

#include "cordic.h"

#endif
