/* SPDX-License-Identifier: GPL-2.0 */
/* MyNOS: Linux's drivers/bcma/bcma_private.h, what bcma.c has of it: the
   bus's log onto brcmsd's (errors and warnings said, the rest into the
   record), the calls between its parts; PCIe Gen 2, the PCI host mode,
   MIPS, GPIO and flash as their "not configured" inlines */

#ifndef LINUX_BCMA_PRIVATE_H_
#define LINUX_BCMA_PRIVATE_H_

#include "brcmscompat.h"
#include "linux/bcma/bcma.h"

#define bcma_err(bus, fmt, ...)   brcms_compat_log(0, "bcma: " fmt, ##__VA_ARGS__)
#define bcma_warn(bus, fmt, ...)  brcms_compat_log(1, "bcma: " fmt, ##__VA_ARGS__)
#define bcma_info(bus, fmt, ...)  brcms_compat_log(2, "bcma: " fmt, ##__VA_ARGS__)
#define bcma_debug(bus, fmt, ...) brcms_compat_log(3, "bcma: " fmt, ##__VA_ARGS__)

struct bcma_bus;

/* host_pci.c (MyNOS: the probe's part after the PCI setup) */
int bcma_host_pci_attach(struct bcma_bus *bus, struct pci_dev *dev,
			 void __iomem *mmio);

/* main.c */
bool bcma_wait_value(struct bcma_device *core, u16 reg, u32 mask, u32 value,
		     int timeout);
void bcma_prepare_core(struct bcma_bus *bus, struct bcma_device *core);
void bcma_init_bus(struct bcma_bus *bus);
int bcma_bus_register(struct bcma_bus *bus);

/* scan.c */
void bcma_detect_chip(struct bcma_bus *bus);
int bcma_bus_scan(struct bcma_bus *bus);

/* sprom.c */
int bcma_sprom_get(struct bcma_bus *bus);
/* MyNOS: the words read (the SPROM's or the OTP's), for brcmsd's record:
   how many (0: none valid), from where, which source */
extern u16 bcma_sprom_words[];
extern size_t bcma_sprom_nwords;
extern u16 bcma_sprom_offset;
extern const char *bcma_sprom_source;

/* driver_chipcommon.c */
void bcma_core_chipcommon_early_init(struct bcma_drv_cc *cc);
void bcma_core_chipcommon_init(struct bcma_drv_cc *cc);
void bcma_chipco_bcm4331_ext_pa_lines_ctl(struct bcma_drv_cc *cc, bool enable);

/* driver_chipcommon_pmu.c */
void bcma_pmu_early_init(struct bcma_drv_cc *cc);
void bcma_pmu_init(struct bcma_drv_cc *cc);
u32 bcma_pmu_get_alp_clock(struct bcma_drv_cc *cc);

/* driver_pci.c */
u32 bcma_pcie_read(struct bcma_drv_pci *pc, u32 address);
void bcma_core_pci_early_init(struct bcma_drv_pci *pc);
void bcma_core_pci_init(struct bcma_drv_pci *pc);
void bcma_core_pci_up(struct bcma_drv_pci *pc);
void bcma_core_pci_down(struct bcma_drv_pci *pc);

/* driver_pcie2.c (not the BCM4313's: its PCIe core is Gen 1) */
static inline void bcma_core_pcie2_up(struct bcma_drv_pcie2 *pcie2)
{
	(void)pcie2;
	bcma_err(NULL, "PCIe Gen 2 core: not supported\n");
}

static inline bool bcma_core_pci_is_in_hostmode(struct bcma_drv_pci *pc)
{
	(void)pc;
	return false;
}
static inline void bcma_core_pci_hostmode_init(struct bcma_drv_pci *pc)
{
	(void)pc;
}

#endif
