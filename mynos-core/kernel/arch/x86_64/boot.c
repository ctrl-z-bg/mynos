/*
 * MyNOS on x86-64: the boot's information (mynos-gx3x.1).
 *
 * start.asm comes here first, in 64 bits, with what the bootloader gave:
 * Multiboot 1's information (QEMU's -kernel, GRUB on a PC's BIOS), passed
 * on as it is, or Multiboot2's (GRUB under UEFI), made into Multiboot 1's
 * form, which the kernel reads (main.c): the command line, the modules,
 * the memory map. Multiboot2 gives besides the firmware's framebuffer
 * (UEFI has no VGA text) and a copy of ACPI's RSDP (UEFI has no BIOS
 * areas to search: smp.c), kept here.
 *
 * The memory's size: Multiboot 1's mem_upper, the RAM from 1 MB up to the
 * first hole, as before; under UEFI the RAM to its end, the map's holes
 * reserved (x86_64_reserve_holes: the firmware's areas low in the memory,
 * OVMF's at 8 MB, would have ended it there).
 */

#include "global.h"
#include "video.h"
#include "multiboot.h"
#include "kutils.h"
#include "mem/mem.h"
#include "boot.h"
#include "speed.h"

#define MB1_MAGIC 0x2BADB002
#define MB2_MAGIC 0x36D76289

/* the RAM used: as far as the boot's page bitmap reaches (mem.c, until
   the allocator copies it). At 0x32000, below 640 KB, 13.6 GB; for more it
   goes where the map gives room, above the kernel (mynos-cdeq: a PC of
   48 GB), up to RAM_MAX: each page has 4 bytes too in the kernel's
   gigabyte (physicalmem.c), 128 MB then. The direct map is extended to
   the RAM's end (mm.c) */
#define LOW_BITMAP 0x32000
#define BOOT_BITMAP_TOP (((0x9F000ULL - LOW_BITMAP) * 8) << 12)
#define RAM_MAX (128ULL << 30)
unsigned int x86_boot_bitmap = LOW_BITMAP;

struct x86_boot_fb x86_boot_fb;
const uint8_t * x86_boot_rsdp;

static multiboot_info_t info;
static module_t modules[MAXMODULES];
#define MAP_MAX 128
static memory_map_t map[MAP_MAX];
static int map_n;                 /* Multiboot2's map, kept: the holes */
static uint8_t rsdp_copy[36];

/* a page's frame is RAM (the map's type 1); the range it was in the last
   time looked at first: asked of each page at boot, millions of them */
static int ram_in(int i, paddr_t a)
{
  paddr_t base = ((paddr_t)map[i].base_addr_high << 32) | map[i].base_addr_low;
  paddr_t len = ((paddr_t)map[i].length_high << 32) | map[i].length_low;
  return map[i].type == 1 && a >= base && a + 4096 <= base + len;
}

static int is_ram(paddr_t a)
{
  static int last;
  int i;
  if (last < map_n && ram_in(last, a)) return 1;
  for (i = 0; i < map_n; i++)
    if (ram_in(i, a)) { last = i; return 1; }
  return 0;
}

/* the memory types the firmware set, said at boot (mynos-6hp8): the MTRRs
   (their default, the variable ranges), AMD's top of memory and SYSCFG,
   the PAT. On the ASUS X501U (2026-12-23) writing displayd's ordinary
   memory was 5 times slower than writing its DMA memory, reading it fast:
   a range of RAM not write-back? Read only, each register only where
   CPUID says it is there */
static uint64_t mtrr_rdmsr(uint32_t msr)
{
  uint32_t lo, hi;
  __asm__ volatile ("rdmsr" : "=a"(lo), "=d"(hi) : "c"(msr));
  return lo | ((uint64_t)hi << 32);
}
static void hex64(uint64_t v)
{
  int i, started = 0;
  printk("0x");
  for (i = 15; i >= 0; i--) {
    unsigned d = (unsigned)(v >> (4 * i)) & 0xF;
    if (d || started || i == 0) { print_char((char)(d < 10 ? '0' + d : 'a' + d - 10)); started = 1; }
  }
}
static void x86_mtrr_say(void)
{
  uint32_t a, b, c, d, vendor[3], fam;
  int i, n;
  __asm__ volatile ("cpuid" : "=a"(a), "=b"(vendor[0]), "=c"(vendor[2]), "=d"(vendor[1]) : "a"(0));
  __asm__ volatile ("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "a"(1));
  fam = (a >> 8) & 0xF;
  if (fam == 0xF) fam += (a >> 20) & 0xFF;
  if (d & (1u << 12)) {                       /* MTRR */
    uint64_t cap = mtrr_rdmsr(0xFE), def = mtrr_rdmsr(0x2FF);
    printk("Memory types: MTRRs: default ");
    hex64(def);
    printk(", fixed ");
    printk((cap & (1u << 8)) ? "there" : "none");
    n = (int)(cap & 0xFF);
    for (i = 0; i < n && i < 16; i++) {
      uint64_t base = mtrr_rdmsr(0x200 + 2 * i), mask = mtrr_rdmsr(0x201 + 2 * i);
      if (!(mask & (1u << 11))) continue;     /* (not valid) */
      printk("; ");
      hex64(base);
      printk("/");
      hex64(mask);
    }
    printk("\n");
  }
  /* ("Auth": AMD's TOP_MEM, TOP_MEM2, SYSCFG; not under a hypervisor
     (CPUID's bit 31): KVM has no TOP_MEM, its #GP restarted the machine
     in a loop) */
  if (vendor[0] == 0x68747541u && fam >= 0xF && !(c & (1u << 31))) {
    printk("Memory types: AMD TOP_MEM ");
    hex64(mtrr_rdmsr(0xC001001A));
    printk(", TOP_MEM2 ");
    hex64(mtrr_rdmsr(0xC001001D));
    printk(", SYSCFG ");
    hex64(mtrr_rdmsr(0xC0010010));
    printk("\n");
  }
  if (d & (1u << 16)) {                       /* PAT */
    printk("Memory types: PAT ");
    hex64(mtrr_rdmsr(0x277));
    printk("\n");
  }
}

/* the pages below the RAM's end that the map does not give (init_memory:
   ARCH_RESERVE_HOLES): the firmware's, ACPI's, the devices' */
void x86_64_reserve_holes(void)
{
  uint32_t page, n = 0;
  x86_mtrr_say();                           /* (every boot, Multiboot 1's too) */
  if (!map_n) return;                       /* Multiboot 1: mem_upper's */
  for (page = 0; page < __total_phy_pages; page++)
    if (!is_ram((paddr_t)page << 12) && !(__memory_bitmap[page / 8] & (1 << (page % 8)))) {
      __memory_bitmap[page / 8] |= 1 << (page % 8);
      __number_of_free_physical_pages--;
      n++;
    }
  x86_fb_say();
  printk("Memory map: ");
  print_uint(n);
  printk(" pages not RAM below its end\n");
}

/* a device's memory a driver may map (mem.c's __OS_mapPhysical): with
   a memory map, any page it does not give as RAM (a GPU's framebuffer
   in the window below 4 GB; QEMU's ramfb, reserved RAM); without one,
   as before: above the RAM's pages, below 4 GB or above every RAM's end */
int x86_64_device_phys_ok(paddr_t phys, uint32_t npages)
{
  uint32_t i;
  extern paddr_t mem_ram_top;
  if (map_n) {
    for (i = 0; i < npages; i++)
      if (is_ram(phys + ((paddr_t)i << 12))) return 0;
    return 1;
  }
  if ((phys >> 12) < __total_phy_pages) return 0;
  if ((phys >> 12) + npages > 0x100000 && ((phys >> 12) < 0x100000 || phys < mem_ram_top)) return 0;
  return 1;
}

/* The modules GRUB put below 4 MB, moved above it (mynos-gx3x.12). The
   kernel takes the first 4 MB for its own and writes there before it
   reserves the modules' pages: its page bitmap at 0x32000 (320 KB for a
   machine of 8 GB), the processors' trampoline at 0x7000, the pages past
   its image. Under UEFI GRUB puts a module wherever the firmware's map
   has room, low too: on the BMAX Y11 the RAM disk came back damaged
   (programs "not the right magic number", others crashing) once its
   size changed. Moved into the RAM the map gives, above 4 MB and within
   start.asm's identity map (1 GB), clear of the other modules and of
   Multiboot2's information; their lines copied into the kernel too.
   main.c says where each went (module_moved_from) and checks the
   checksums the stick's menu gives. */
#define LOW_TOP   0x400000u
#define IDENT_TOP 0x40000000u
uint32_t module_moved_from[MAXMODULES];
static char module_lines[MAXMODULES][256];

static int clear_of(uint32_t a, uint32_t len, uint32_t mbi, uint32_t mbi_len)
{
  uint32_t i;
  if (a < mbi + mbi_len && mbi < a + len) return 0;
  for (i = 0; i < info.mods_count; i++)
    if (a < modules[i].mod_end && modules[i].mod_start < a + len) return 0;
  return 1;
}

static uint32_t room_for(uint32_t len, uint32_t mbi, uint32_t mbi_len)
{
  int i;
  for (i = 0; i < map_n; i++) {
    uint64_t base = ((uint64_t)map[i].base_addr_high << 32) | map[i].base_addr_low;
    uint64_t top = base + (((uint64_t)map[i].length_high << 32) | map[i].length_low), a;
    if (map[i].type != 1) continue;
    if (top > IDENT_TOP) top = IDENT_TOP;
    for (a = base < LOW_TOP ? LOW_TOP : (base + 0xFFF) & ~0xFFFULL; a + len <= top; a += 0x1000)
      if (clear_of((uint32_t)a, len, mbi, mbi_len)) return (uint32_t)a;
  }
  return 0;
}

static void move_low_modules(uint32_t mbi, uint32_t mbi_len)
{
  uint32_t i, k;
  for (i = 0; i < info.mods_count; i++) {          /* their lines first: in the kernel */
    const char * s = (const char *)(vaddr_t)modules[i].string;
    for (k = 0; s && s[k] && k < sizeof module_lines[i] - 1; k++) module_lines[i][k] = s[k];
    module_lines[i][k] = 0;
    modules[i].string = (uint32_t)BOOT_PA(module_lines[i]);   /* (physical, as Multiboot's) */
  }
  for (i = 0; i < info.mods_count; i++) {
    uint32_t len = modules[i].mod_end - modules[i].mod_start, to;
    const uint8_t * from;
    uint8_t * dst;
    if (modules[i].mod_start >= LOW_TOP) continue;
    to = room_for(len, mbi, mbi_len);
    if (!to) continue;                               /* (said by main.c: not moved) */
    from = (const uint8_t *)(vaddr_t)modules[i].mod_start;
    dst = (uint8_t *)(vaddr_t)to;
    for (k = 0; k < len; k++) dst[k] = from[k];
    module_moved_from[i] = modules[i].mod_start;
    modules[i].mod_start = to;
    modules[i].mod_end = to + len;
  }
}

static multiboot_info_t * from_multiboot2(uint32_t addr)
{
  uint8_t * p = (uint8_t *)(vaddr_t)addr;
  uint8_t * end = p + *(uint32_t *)p;
  uint64_t ram_top = 0;
  int i;

  kmemset(&info, 0, sizeof info);
  info.mods_addr = (uint32_t)BOOT_PA(modules);   /* (physical, as Multiboot's) */
  info.flags = 0x8;                         /* modules (none, maybe) */
  for (p += 8; p + 8 <= end; p += (*(uint32_t *)(p + 4) + 7) & ~7u) {
    uint32_t type = *(uint32_t *)p, size = *(uint32_t *)(p + 4);
    if (type == 0) break;
    switch (type) {
    case 1:                                 /* the command line */
      info.cmdline = (uint32_t)(vaddr_t)(p + 8);
      info.flags |= 0x4;
      break;
    case 3:                                 /* a module */
      if (info.mods_count < MAXMODULES) {
        module_t * m = &modules[info.mods_count++];
        m->mod_start = *(uint32_t *)(p + 8);
        m->mod_end = *(uint32_t *)(p + 12);
        m->string = (uint32_t)(vaddr_t)(p + 16);
        m->reserved = 0;
      }
      break;
    case 4:                                 /* basic memory information */
      info.mem_lower = *(uint32_t *)(p + 8);
      info.mem_upper = *(uint32_t *)(p + 12);
      info.flags |= 0x1;
      break;
    case 6: {                               /* the memory map */
      uint32_t esize = *(uint32_t *)(p + 8);
      uint8_t * e;
      for (e = p + 16; e + 24 <= p + size && map_n < MAP_MAX; e += esize) {
        uint64_t base = *(uint64_t *)e, len = *(uint64_t *)(e + 8);
        uint32_t t = *(uint32_t *)(e + 16);
        memory_map_t * m = &map[map_n++];
        m->size = 20;
        m->base_addr_low = (uint32_t)base;
        m->base_addr_high = (uint32_t)(base >> 32);
        m->length_low = (uint32_t)len;
        m->length_high = (uint32_t)(len >> 32);
        m->type = t;
        if (t == 1 && base + len > ram_top) ram_top = base + len;
      }
      info.mmap_addr = (uint32_t)BOOT_PA(map);
      info.mmap_length = map_n * sizeof(memory_map_t);
      info.flags |= 0x40;
      break;
    }
    case 8:                                 /* the framebuffer */
      x86_boot_fb.addr = *(uint64_t *)(p + 8);
      x86_boot_fb.pitch = *(uint32_t *)(p + 16);
      x86_boot_fb.width = *(uint32_t *)(p + 20);
      x86_boot_fb.height = *(uint32_t *)(p + 24);
      x86_boot_fb.bpp = p[28];
      x86_boot_fb.type = p[29];
      if (x86_boot_fb.type == 1) {          /* RGB: where each colour is */
        x86_boot_fb.red_pos = p[32];  x86_boot_fb.red_size = p[33];
        x86_boot_fb.green_pos = p[34]; x86_boot_fb.green_size = p[35];
        x86_boot_fb.blue_pos = p[36]; x86_boot_fb.blue_size = p[37];
      }
      break;
    case 14:                                /* ACPI's RSDP, version 1 */
    case 15:                                /* version 2 (preferred) */
      if (type == 15 || !x86_boot_rsdp) {
        uint32_t n = size - 8 < sizeof rsdp_copy ? size - 8 : sizeof rsdp_copy;
        for (i = 0; i < (int)n; i++) rsdp_copy[i] = p[8 + i];
        x86_boot_rsdp = rsdp_copy;
      }
      break;
    }
  }
  move_low_modules((uint32_t)addr, (uint32_t)(end - (uint8_t *)(vaddr_t)addr));
  /* the memory: to the RAM's end (the holes reserved) */
  if (ram_top > BOOT_BITMAP_TOP) {
    uint32_t len, at;
    if (ram_top > RAM_MAX) ram_top = RAM_MAX;
    len = (uint32_t)((ram_top + 0x7FFF) >> 15);      /* a bit a page */
    at = room_for(len, (uint32_t)addr, (uint32_t)(end - (uint8_t *)(vaddr_t)addr));
    if (at) {
      x86_boot_bitmap = at;
      mem_reserveAtBoot(at, len);           /* (mapped and kept until it is copied) */
    } else ram_top = BOOT_BITMAP_TOP;
  }
  if (ram_top) _asm_global_mem_size = (uint32_t)(ram_top >> 20);
  else _asm_global_mem_size = info.mem_upper / 1024 + 1;
  x86_fb_text_init();                       /* the screen, before any message */
  return &info;
}

/* "nopit" on the kernel's command line: the PIT taken for one that does
   not count (clock.c's way tried where it does); "nohwp", "nodeep", "clocklog": speed.c */
int x86_option_nopit;
static int option(const multiboot_info_t * mb, const char * w)
{
  const char * s;
  int i;
  if (!(mb->flags & 0x4)) return 0;
  for (s = (const char *)(vaddr_t)mb->cmdline; *s; s++) {
    for (i = 0; w[i] && s[i] == w[i]; i++) ;
    if (!w[i] && (s[i] == 0 || s[i] == ' ') &&
        (s == (const char *)(vaddr_t)mb->cmdline || s[-1] == ' '))
      return 1;
  }
  return 0;
}
static void options(const multiboot_info_t * mb)
{
  x86_option_nopit = option(mb, "nopit");
  x86_option_nohwp = option(mb, "nohwp");
  x86_option_nodeep = option(mb, "nodeep");
  x86_option_clocklog = option(mb, "clocklog");
}

/* start.asm's: the information in Multiboot 1's form, the memory's size
   set */
multiboot_info_t * x86_64_boot_info(uint32_t magic, uint32_t addr)
{
  /* (Multiboot 1's information where the boot loader left it, in the
     boot's pages: BOOT_VA, as main.c reads every address it gives) */
  multiboot_info_t * mb = (multiboot_info_t *)BOOT_VA(addr);
  if (magic == MB2_MAGIC) {
    mb = from_multiboot2(addr);
    options(mb);
    return mb;
  }
  options(mb);
  /* Multiboot 1: mem_upper, the KB above the first MB */
  _asm_global_mem_size = mb->mem_upper / 1024 + 1;
  (void)MB1_MAGIC;
  return mb;
}
