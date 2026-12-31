/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * intel_regs.h: the GT's registers and commands gpud's Intel backend uses
 * (mynos-rawl.5). From Intel's public Programmer's Reference Manuals (Ivy
 * Bridge Vol. 1 parts 3-4, the blitter and the memory interface; Skylake's
 * and Kaby Lake's Vol. 2 command and register references, Vol. 7 the
 * execlists) and Linux's i915 (MIT: i915_reg.h, intel_gpu_commands.h,
 * intel_lrc_reg.h), whose names are kept.
 */
#ifndef INTEL_REGS_H
#define INTEL_REGS_H

/* ---- PCI configuration of 00:02.0 ---- */
#define PCI_GMCH_CTRL          0x50            /* (16 bits) Gen6/7: GTT 9:8 (MB), stolen 7:3 (x 32 MB);
                                                  Gen8+: GTT 7:6 (1 << n MB), stolen 15:8 */
#define PCI_BDSM               0x5C            /* the stolen memory's base, 31:20 */

/* ---- masked registers: the bits' mask in 31:16 ---- */
#define MASKED_ON(b)           ((b) << 16 | (b))
#define MASKED_OFF(b)          ((b) << 16)

/* ---- forcewake ---- */
#define FORCEWAKE              0xA18C          /* Gen6/7, single-threaded: 1 */
#define FORCEWAKE_ACK          0x130090
#define FORCEWAKE_MT           0xA188          /* Gen7 multi-threaded (masked); Gen9: the GT's (blitter's) */
#define FORCEWAKE_MT_ACK       0x130040
#define FORCEWAKE_ACK_GT_GEN9  0x130044
#define FORCEWAKE_RENDER_GEN9  0xA278
#define FORCEWAKE_ACK_RENDER_GEN9 0x0D84
#define FORCEWAKE_MEDIA_GEN9   0xA270
#define FORCEWAKE_ACK_MEDIA_GEN9 0x0D88
#define FORCEWAKE_KERNEL       (1u << 0)
#define FORCEWAKE_KERNEL_FALLBACK (1u << 15)
#define ECOBUS                 0xA180
#define FORCEWAKE_MT_ENABLE    (1u << 5)
#define GEN6_GT_THREAD_STATUS  0x13805C        /* 2:0: the GT's threads not yet awake */

/* ---- the GT's power and clock: read (the probe of a batch's phases);
   GEN6_RPNSWREQ (and RP_CONTROL if off) written while there is work,
   GEN6_RC_CONTROL and GEN9_PG_ENABLE only by the gpubltrc6 and
   gpubltpg switches, journaled, given back at the end ---- */
#define GEN6_RPNSWREQ          0xA008          /* the frequency asked (Gen9: 31:23; Gen6/7: 31:25) */
#define GEN6_RPSTAT1           0xA01C          /* CAGF, the actual (Gen9: 31:23 x 50/3 MHz; Gen7: 14:8 x 50 MHz) */
#define GEN6_RP_CONTROL        0xA024
#define GEN6_RC_CONTROL        0xA090          /* RC6's enables (0: off) */
#define GEN6_RC_STATE          0xA094
#define GEN9_PG_ENABLE         0xA210          /* the render's (0) and media's (1) power gating */
#define GEN9_PWRGT_DOMAIN_STATUS 0xA2A0
#define GEN6_GT_CORE_STATUS    0x138060        /* 2:0 the GT's state: 0 RC0, 2 RC3, 3 RC6, 4 RC7 (no forcewake needed) */
#define GEN6_GT_GFX_RC6        0x138108        /* RC6's residency (a counter) */
#define GEN6_RP_STATE_CAP      0x145998        /* Gen6-9 (not Atom's): RP0 7:0, RP1 15:8, RPn 23:16, x 50 MHz */
#define BXT_RP_STATE_CAP       0x138170        /* Apollo and Gemini Lake: RP0 23:16, RP1 15:8, RPn 7:0, x 50/3 MHz */

/* ---- the GT's memory ---- */
#define GFX_FLSH_CNTL_GEN6     0x101008        /* 1: the GTT's TLBs invalidated */
#define GEN8_PRIVATE_PAT_LO    0x40E0          /* the PPAT's entries 0-3, a byte each */
#define GEN8_PRIVATE_PAT_HI    0x40E4
#define CHV_PPAT_SNOOP         (1u << 6)       /* Atom's (Cherryview, Apollo and Gemini Lake): snooped */
#define GEN6_GDRST             0x941C
#define GEN6_GRDOM_BLT         (1u << 3)
#define GEN7_ERR_INT           0x44040         /* (the display's: read only here) */
#define GEN6_RING_FAULT_BCS    0x4294          /* Gen6/7: the blitter's faults */
#define GEN8_RING_FAULT_REG    0x4094          /* Gen8+: all engines' */
#define GEN8_FAULT_TLB_DATA0   0x4B10
#define GEN8_FAULT_TLB_DATA1   0x4B14
#define GEN6_PTE_VALID         1u
#define GEN6_PTE_UNCACHED      (1u << 1)
#define GEN6_PTE_CACHE_LLC     (2u << 1)
#define GEN8_PAGE_PRESENT      1ull
#define GEN8_PAGE_RW           2ull

/* ---- an engine's registers: the blitter's at 0x22000 ---- */
#define BLT_RING_BASE          0x22000
#define RING_TAIL(b)           ((b) + 0x30)
#define RING_HEAD(b)           ((b) + 0x34)
#define RING_START(b)          ((b) + 0x38)
#define RING_CTL(b)            ((b) + 0x3C)
#define RING_ACTHD_UDW(b)      ((b) + 0x5C)
#define RING_IPEIR(b)          ((b) + 0x64)
#define RING_IPEHR(b)          ((b) + 0x68)
#define RING_INSTDONE(b)       ((b) + 0x6C)
#define RING_INSTPS(b)         ((b) + 0x70)
#define RING_ACTHD(b)          ((b) + 0x74)
#define RING_HWS_PGA(b)        ((b) + 0x80)    /* Gen8+ */
#define RING_HWSTAM(b)         ((b) + 0x98)
#define RING_MI_MODE(b)        ((b) + 0x9C)
#define RING_IMR(b)            ((b) + 0xA8)
#define RING_EIR(b)            ((b) + 0xB0)
#define RING_ESR(b)            ((b) + 0xB8)
#define RING_INSTPM(b)         ((b) + 0xC0)
#define RING_RESET_CTL(b)      ((b) + 0xD0)    /* Gen8+ */
#define RING_BBSTATE(b)        ((b) + 0x110)
#define RING_SBBADDR(b)        ((b) + 0x114)
#define RING_SBBSTATE(b)       ((b) + 0x118)
#define RING_SBBADDR_UDW(b)    ((b) + 0x11C)
#define RING_BBADDR(b)         ((b) + 0x140)
#define RING_BBADDR_UDW(b)     ((b) + 0x168)
#define RING_ELSP(b)           ((b) + 0x230)
#define RING_EXECLIST_STATUS_LO(b) ((b) + 0x234)
#define RING_EXECLIST_STATUS_HI(b) ((b) + 0x238)
#define RING_CONTEXT_CONTROL(b) ((b) + 0x244)
#define GEN8_RING_PDP_LDW(b, n) ((b) + 0x270 + (n) * 8)
#define GEN8_RING_PDP_UDW(b, n) ((b) + 0x270 + (n) * 8 + 4)
#define RING_MODE_GEN7(b)      ((b) + 0x29C)
#define RING_TIMESTAMP(b)      ((b) + 0x358)
#define RING_CONTEXT_STATUS_BUF_LO(b, i) ((b) + 0x370 + (i) * 8)
#define RING_CONTEXT_STATUS_BUF_HI(b, i) ((b) + 0x370 + (i) * 8 + 4)
#define RING_CONTEXT_STATUS_PTR(b) ((b) + 0x3A0)
#define RING_CTX_TIMESTAMP(b)  ((b) + 0x3A8)
#define BLT_HWS_PGA_GEN7       0x4280
/* the video engine's: at 0x12000 */
#define BSD_RING_BASE          0x12000
#define BSD_HWS_PGA_GEN7       0x4180
#define GEN6_GRDOM_MEDIA       (1u << 2)
#define GEN6_RING_FAULT_VCS    0x4194
#define GEN6_BSD_SLEEP_PSMI_CONTROL 0x12050
#define GEN6_BSD_SLEEP_MSG_DISABLE  (1u << 0)
#define GEN6_BSD_SLEEP_INDICATOR    (1u << 3)
#define GEN6_BSD_RNCID         0x12198

/* the render engine's (Gen7): at 0x2000 */
#define RENDER_RING_BASE       0x2000
#define RENDER_HWS_PGA_GEN7    0x4080
#define GEN6_GRDOM_RENDER      (1u << 1)
#define GEN6_RING_FAULT_RCS    0x4094
#define RING_PP_DIR_DCLV(b)    ((b) + 0x220)
#define PP_DIR_DCLV_2G         0xFFFFFFFFu
#define RING_PP_DIR_BASE(b)    ((b) + 0x228)
#define GEN7_CXT_SIZE          0x21A8
#define GAM_ECOCHK             0x4090
#define ECOCHK_PPGTT_GFDT_IVB  (1u << 4)
#define ECOCHK_PPGTT_LLC_IVB   (1u << 3)
#define GAC_ECO_BITS           0x14090
#define ECOBITS_PPGTT_CACHE64B (3u << 8)

#define GEN7_L3SQCREG1         0xB010
#define GEN7_L3CNTLREG2        0xB020
#define GEN7_L3CNTLREG3        0xB024
#define INSTPM_CONST_OFFSET_DISABLE (1u << 6)
#define INSTPM_FORCE_ORDERING  (1u << 7)

#define RING_VALID             1u
#define RING_NR_PAGES          0x001FF000u
#define TAIL_ADDR              0x001FFFF8u
#define HEAD_ADDR              0x001FFFFCu
#define STOP_RING              (1u << 8)
#define MODE_IDLE              (1u << 9)
#define INSTPM_TLB_INVALIDATE  (1u << 9)
#define INSTPM_SYNC_FLUSH      (1u << 5)
#define GFX_RUN_LIST_ENABLE    (1u << 15)
#define GFX_PPGTT_ENABLE       (1u << 9)
#define RESET_CTL_REQUEST_RESET (1u << 0)
#define RESET_CTL_READY_TO_RESET (1u << 1)
#define RESET_CTL_CAT_ERROR    (1u << 2)
#define RING_BB_PPGTT          (1u << 5)
#define CTX_CTRL_INHIBIT_SYN_CTX_SWITCH (1u << 3)
#define CTX_CTRL_ENGINE_CTX_RESTORE_INHIBIT (1u << 0)
#define GEN8_CSB_ENTRIES       6
#define GEN8_CSB_PTR_MASK      0x7u
#define GEN8_CTX_STATUS_IDLE_ACTIVE (1u << 0)
#define GEN8_CTX_STATUS_PREEMPTED   (1u << 1)
#define GEN8_CTX_STATUS_ELEMENT_SWITCH (1u << 2)
#define GEN8_CTX_STATUS_ACTIVE_IDLE (1u << 3)
#define GEN8_CTX_STATUS_COMPLETE    (1u << 4)
#define GEN8_CTX_STATUS_LITE_RESTORE (1u << 15)

/* the context descriptor (Gen8+) */
#define GEN8_CTX_VALID         (1ull << 0)
#define GEN8_CTX_ADDRESSING_LEGACY_32B (1ull << 3)
#define GEN8_CTX_PRIVILEGE     (1ull << 8)
#define GEN8_CTX_ID_SHIFT      32

/* the logical ring context's register state (Gen8/9's offsets in dwords,
   i915's intel_lrc_reg.h for an engine other than the render's) */
#define LRC_STATE_PAGE         1               /* (page 0: the per-process status page) */
#define CTX_LRI_HEADER_0       0x01
#define CTX_CONTEXT_CONTROL    0x02
#define CTX_RING_HEAD          0x04
#define CTX_RING_TAIL          0x06
#define CTX_RING_BUFFER_START  0x08
#define CTX_RING_BUFFER_CONTROL 0x0A
#define CTX_BB_HEAD_U          0x0C
#define CTX_BB_HEAD_L          0x0E
#define CTX_BB_STATE           0x10
#define CTX_SECOND_BB_HEAD_U   0x12
#define CTX_SECOND_BB_HEAD_L   0x14
#define CTX_SECOND_BB_STATE    0x16
#define CTX_LRI_HEADER_1       0x21
#define CTX_CTX_TIMESTAMP      0x22
#define CTX_PDP3_UDW           0x24
#define CTX_PDP3_LDW           0x26
#define CTX_PDP2_UDW           0x28
#define CTX_PDP2_LDW           0x2A
#define CTX_PDP1_UDW           0x2C
#define CTX_PDP1_LDW           0x2E
#define CTX_PDP0_UDW           0x30
#define CTX_PDP0_LDW           0x32

/* ---- commands ---- */
#define MI_INSTR(op, flags)    ((unsigned int)(op) << 23 | (flags))
#define MI_NOOP                0u
#define MI_FLUSH_DW            MI_INSTR(0x26, 1)        /* Gen6/7: 3 dwords; Gen8+: + 1 (4) */
#define MI_FLUSH_DW_STORE_INDEX (1u << 21)
#define MI_INVALIDATE_TLB      (1u << 18)
#define GEN9_MFX0_MOCS(i)      (0xC900 + (i) * 4)
#define TILECTL                0x101000        /* (Gen6/7) the tiles' bit 6 swizzled by the memory's channels, */
#define TILECTL_SWZCTL         (1u << 0)
#define ARB_MODE               0x4030          /* and the GT told so */
#define ARB_MODE_SWIZZLE_IVB   (1u << 5)
#define MI_INVALIDATE_BSD      (1u << 7)
#define MI_BATCH_BUFFER_START  MI_INSTR(0x31, 0)        /* Gen7: 2 dwords, the global GTT; Gen8+ + 1 (3) */
#define MI_BATCH_BUFFER_END    MI_INSTR(0x0A, 0)
#define MI_BATCH_PPGTT         (1u << 8)
#define MI_FLUSH_DW_OP_STOREDW (1u << 14)
#define MI_FLUSH_DW_USE_GTT    (1u << 2)
#define MI_STORE_DWORD_IMM_GEN4 MI_INSTR(0x20, 2)       /* 4 dwords: Gen4-7 (0, address), Gen8+ (address lo, hi) */
#define MI_USE_GGTT            (1u << 22)
#define MI_LOAD_REGISTER_IMM(n) MI_INSTR(0x22, 2 * (n) - 1)
#define MI_STORE_REGISTER_MEM  MI_INSTR(0x24, 1)        /* Gen7: 3 dwords (register, address); Gen8+ + 1 (4: address lo, hi) */
#define MI_ARB_ON_OFF          MI_INSTR(0x08, 0)        /* + 1: on */
#define MI_SET_CONTEXT         MI_INSTR(0x18, 0)
#define MI_MM_SPACE_GTT        (1u << 8)
#define MI_SAVE_EXT_STATE_EN   (1u << 3)
#define MI_RESTORE_EXT_STATE_EN (1u << 2)
#define MI_RESTORE_INHIBIT     (1u << 0)
#define PIPE_CONTROL_4         (3u << 29 | 3u << 27 | 2u << 24 | 2)     /* 4 dwords: flags, address, value */
#define PC_GLOBAL_GTT          (1u << 24)
#define PC_CS_STALL            (1u << 20)
#define PC_TLB_INVALIDATE      (1u << 18)
#define PC_MEDIA_STATE_CLEAR   (1u << 16)
#define PC_QW_WRITE            (1u << 14)
#define PC_RT_FLUSH            (1u << 12)
#define PC_INSTR_INVALIDATE    (1u << 11)
#define PC_TEX_INVALIDATE      (1u << 10)
#define PC_FLUSH_ENABLE        (1u << 7)
#define PC_DC_FLUSH            (1u << 5)
#define PC_VF_INVALIDATE       (1u << 4)
#define PC_CONST_INVALIDATE    (1u << 3)
#define PC_STATE_INVALIDATE    (1u << 2)
#define PC_STALL_SCOREBOARD    (1u << 1)
#define PC_DEPTH_FLUSH         (1u << 0)
#define PC_FLUSH_ALL           (PC_RT_FLUSH | PC_DEPTH_FLUSH | PC_DC_FLUSH | PC_FLUSH_ENABLE)
#define PC_INVALIDATE_ALL      (PC_TLB_INVALIDATE | PC_INSTR_INVALIDATE | PC_TEX_INVALIDATE | PC_VF_INVALIDATE | PC_CONST_INVALIDATE | \
                                PC_STATE_INVALIDATE | PC_MEDIA_STATE_CLEAR)
#define MI_LRI_FORCE_POSTED    (1u << 12)
#define XY_SRC_COPY_BLT        (2u << 29 | 0x53u << 22) /* + 6 (8 dwords), Gen8+ + 8 (10) */
#define XY_COLOR_BLT           (2u << 29 | 0x50u << 22) /* + 4 (6 dwords), Gen8+ + 5 (7) */
#define BLT_WRITE_ALPHA        (1u << 21)
#define BLT_WRITE_RGB          (1u << 20)
#define BLT_DEPTH_32           (3u << 24)
#define BLT_ROP_SRC_COPY       (0xCCu << 16)
#define BLT_ROP_COLOR_COPY     (0xF0u << 16)

/* ---- the display engine's, read only by gpud (where the screen is) ---- */
#define PIPESRC(p)             (0x6001C + (p) * 0x1000)
#define PIPECONF(p)            (0x70008 + (p) * 0x1000)
#define DSPCNTR(p)             (0x70180 + (p) * 0x1000)    /* (Gen9: PLANE_CTL) */
#define DSPSTRIDE(p)           (0x70188 + (p) * 0x1000)
#define DSPSURF(p)             (0x7019C + (p) * 0x1000)

#endif
