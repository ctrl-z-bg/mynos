/*
 * radeon_regs.h: the registers, packets and shader fields gpud uses on an
 * Evergreen-class Radeon (Palm: Wrestler, DCE 4.1). No AMD documentation:
 * the names and numbers are Linux's (drivers/gpu/drm/radeon: evergreend.h,
 * evergreen_reg.h, r600d.h; MIT licence, Advanced Micro Devices, Inc. and
 * Alex Deucher) and Mesa's (src/gallium/drivers/r600: eg_sq.h, evergreend.h,
 * r600_isa.c, r600_formats.h; MIT licence, Jerome Glisse and others).
 *
 *   Copyright 2010 Advanced Micro Devices, Inc.
 *   Copyright 2010 Jerome Glisse
 *
 *   Permission is hereby granted, free of charge, to any person obtaining a
 *   copy of this software and associated documentation files (the
 *   "Software"), to deal in the Software without restriction, including
 *   without limitation the rights to use, copy, modify, merge, publish,
 *   distribute, sublicense, and/or sell copies of the Software, and to
 *   permit persons to whom the Software is furnished to do so, subject to
 *   the following conditions: The above copyright notice and this
 *   permission notice shall be included in all copies or substantial
 *   portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT
 *   WARRANTY OF ANY KIND, EXPRESS OR IMPLIED.
 */
#ifndef RADEON_REGS_H
#define RADEON_REGS_H

/* ---- the bus interface, the memory controller ---- */
#define SRBM_STATUS                 0x0E50
#define SRBM_SOFT_RESET             0x0E60
#define   SOFT_RESET_DMA            (1u << 20)
#define SRBM_STATUS2                0x0EC4
#define   DMA_BUSY                  (1u << 5)
#define SRBM_READ_ERROR             0x0E98
#define VM_L2_CNTL                  0x1400
#define VM_L2_CNTL2                 0x1404
#define VM_L2_CNTL3                 0x1408
#define VM_L2_STATUS                0x140C
#define VM_CONTEXT0_CNTL            0x1410
#define VM_CONTEXT1_CNTL            0x1414
#define VM_CONTEXT0_REQUEST_RESPONSE 0x1470
#define VM_CONTEXT1_PROTECTION_FAULT_STATUS 0x14DC
#define VM_CONTEXT1_PROTECTION_FAULT_ADDR 0x14FC
#define VM_CONTEXT0_PROTECTION_FAULT_DEFAULT_ADDR 0x1518
#define VM_CONTEXT0_PAGE_TABLE_BASE_ADDR 0x153C
#define VM_CONTEXT0_PAGE_TABLE_START_ADDR 0x155C
#define VM_CONTEXT0_PAGE_TABLE_END_ADDR 0x157C
#define MC_SHARED_CHMAP             0x2004
#define MC_VM_FB_LOCATION           0x2024
#define MC_VM_AGP_TOP               0x2028      /* (>> 16: 64 KB units on Evergreen, evergreen_mc_program) */
#define MC_VM_AGP_BOT               0x202C
#define MC_VM_AGP_BASE              0x2030
#define MC_VM_SYSTEM_APERTURE_LOW_ADDR 0x2034   /* (>> 12) */
#define MC_VM_SYSTEM_APERTURE_HIGH_ADDR 0x2038
#define MC_VM_SYSTEM_APERTURE_DEFAULT_ADDR 0x203C
#define MC_VM_MB_L1_TLB0_CNTL       0x2234      /* ... TLB3 at + 12 */
#define FUS_MC_VM_MD_L1_TLB0_CNTL   0x265C      /* (Fusion's: Palm, Sumo) ... TLB2 at + 8 */
#define FUS_MC_ARB_RAMCFG           0x2768
#define MC_FUS_VM_FB_OFFSET         0x2898
#define HDP_HOST_PATH_CNTL          0x2C00
#define HDP_NONSURFACE_BASE         0x2C04
#define HDP_NONSURFACE_INFO         0x2C08
#define HDP_NONSURFACE_SIZE         0x2C0C
#define HDP_ADDR_CONFIG             0x2F48
#define HDP_MISC_CNTL               0x2F4C
#define CONFIG_MEMSIZE              0x5428
#define HDP_MEM_COHERENCY_FLUSH_CNTL 0x5480
#define HDP_REG_COHERENCY_FLUSH_CNTL 0x54A0
#define BIF_FB_EN                   0x5490
/* the TLBs' and the L2's bits (evergreend.h) */
#define ENABLE_L2_CACHE             (1u << 0)
#define ENABLE_L2_FRAGMENT_PROCESSING (1u << 1)
#define ENABLE_L2_PTE_CACHE_LRU_UPDATE_BY_WRITE (1u << 9)
#define EFFECTIVE_L2_QUEUE_SIZE(x)  ((unsigned)(x) << 14)
#define BANK_SELECT(x)              ((unsigned)(x) << 0)
#define CACHE_UPDATE_MODE(x)        ((unsigned)(x) << 6)
#define ENABLE_L1_TLB               (1u << 0)
#define ENABLE_L1_FRAGMENT_PROCESSING (1u << 1)
#define SYSTEM_ACCESS_MODE_NOT_IN_SYS (3u << 3)
#define SYSTEM_APERTURE_UNMAPPED_ACCESS_PASS_THRU (0u << 5)
#define EFFECTIVE_L1_TLB_SIZE(x)    ((unsigned)(x) << 15)
#define EFFECTIVE_L1_QUEUE_SIZE(x)  ((unsigned)(x) << 18)
#define ENABLE_CONTEXT              (1u << 0)
#define PAGE_TABLE_DEPTH(x)         ((unsigned)(x) << 1)
#define RANGE_PROTECTION_FAULT_ENABLE_DEFAULT (1u << 4)
/* a GART entry (r600's PTE: 64 bits, the page's address in 51:12) */
#define PTE_VALID                   (1u << 0)
#define PTE_SYSTEM                  (1u << 1)
#define PTE_SNOOPED                 (1u << 2)
#define PTE_READABLE                (1u << 5)
#define PTE_WRITEABLE               (1u << 6)

/* ---- the async DMA engine (r600d.h, evergreend.h) ---- */
#define DMA_RB_CNTL                 0xD000
#define   DMA_RB_ENABLE             (1u << 0)
#define   DMA_RB_SIZE(x)            ((unsigned)(x) << 1)   /* log2 of its dwords */
#define   DMA_RPTR_WRITEBACK_ENABLE (1u << 12)
#define DMA_RB_BASE                 0xD004
#define DMA_RB_RPTR                 0xD008
#define DMA_RB_WPTR                 0xD00C
#define DMA_RB_RPTR_ADDR_HI         0xD01C
#define DMA_RB_RPTR_ADDR_LO         0xD020
#define DMA_IB_CNTL                 0xD024
#define   DMA_IB_ENABLE             (1u << 0)
#define DMA_IB_RPTR                 0xD028
#define DMA_CNTL                    0xD02C
#define   CTXEMPTY_INT_ENABLE       (1u << 28)
#define DMA_STATUS_REG              0xD034
#define DMA_SEM_INCOMPLETE_TIMER_CNTL 0xD044
#define DMA_SEM_WAIT_FAIL_TIMER_CNTL 0xD048
#define DMA_TILING_CONFIG           0xD0B8
#define DMA_MODE                    0xD0BC
#define DMA_PACKET(cmd, sub, n)     ((unsigned)((cmd) & 0xF) << 28 | (unsigned)((sub) & 0xFF) << 20 | (unsigned)((n) & 0xFFFFF))
#define DMA_PACKET_WRITE            0x2
#define DMA_PACKET_COPY             0x3
#define DMA_PACKET_FENCE            0x6
#define DMA_PACKET_TRAP             0x7
#define DMA_PACKET_SRBM_WRITE       0x9
#define DMA_PACKET_NOP              0xF

/* ---- the graphics block: the command processor, the 3D engine ---- */
#define GRBM_CNTL                   0x8000
#define GRBM_STATUS                 0x8010
#define GRBM_STATUS_SE0             0x8014
#define GRBM_SOFT_RESET             0x8020
#define   SOFT_RESET_CP             (1u << 0)
#define   SOFT_RESET_PA             (1u << 5)
#define   SOFT_RESET_SPI            (1u << 8)
#define   SOFT_RESET_SH             (1u << 9)
#define   SOFT_RESET_SX             (1u << 10)
#define   SOFT_RESET_VGT            (1u << 14)
#define GRBM_GFX_INDEX              0x802C
#define WAIT_UNTIL                  0x8040
#define   WAIT_3D_IDLE              (1u << 15)
#define   WAIT_3D_IDLECLEAN         (1u << 17)
#define SCRATCH_REG0                0x8500       /* ... SCRATCH_REG7 at 0x851C */
#define SCRATCH_UMSK                0x8540
#define SCRATCH_ADDR                0x8544
#define CP_SEM_WAIT_TIMER           0x85BC
#define CP_SEM_INCOMPLETE_TIMER_CNTL 0x85C8
#define CP_COHER_CNTL               0x85F0
#define CP_STALLED_STAT1            0x8674
#define CP_STALLED_STAT2            0x8678
#define CP_BUSY_STAT                0x867C
#define CP_STAT                     0x8680
#define CP_ME_CNTL                  0x86D8
#define   CP_ME_HALT                (1u << 28)
#define   CP_PFP_HALT               (1u << 26)
#define CP_RB_RPTR                  0x8700
#define CP_RB_WPTR_DELAY            0x8704
#define CP_QUEUE_THRESHOLDS         0x8760
#define CP_MEQ_THRESHOLDS           0x8764
#define CP_PERFMON_CNTL             0x87FC
#define VGT_CACHE_INVALIDATION      0x88C4
#define VGT_GS_VERTEX_REUSE         0x88D4
#define VGT_PRIMITIVE_TYPE          0x8958
#define VGT_NUM_INSTANCES           0x8974
#define CC_GC_SHADER_PIPE_CONFIG    0x8950
#define PA_CL_ENHANCE               0x8A14
#define PA_SU_LINE_STIPPLE_VALUE    0x8A60
#define PA_SC_LINE_STIPPLE_STATE    0x8B10
#define PA_SC_FORCE_EOV_MAX_CNTS    0x8B24
#define PA_SC_FIFO_SIZE             0x8BCC
#define SQ_CONFIG                   0x8C00
#define SQ_GPR_RESOURCE_MGMT_1      0x8C04
#define SQ_GPR_RESOURCE_MGMT_2      0x8C08
#define SQ_GPR_RESOURCE_MGMT_3      0x8C0C
#define SQ_THREAD_RESOURCE_MGMT     0x8C18
#define SQ_THREAD_RESOURCE_MGMT_2   0x8C1C
#define SQ_GLOBAL_GPR_RESOURCE_MGMT_1 0x8C10
#define SQ_GLOBAL_GPR_RESOURCE_MGMT_2 0x8C14
#define SQ_STACK_RESOURCE_MGMT_1    0x8C20
#define SQ_STACK_RESOURCE_MGMT_2    0x8C24
#define SQ_STACK_RESOURCE_MGMT_3    0x8C28
#define SQ_MS_FIFO_SIZES            0x8CF0
#define SQ_DYN_GPR_CNTL_PS_FLUSH_REQ 0x8D8C
#define SQ_LDS_RESOURCE_MGMT        0x8E2C
#define SX_EXPORT_BUFFER_SIZES      0x900C
#define SX_DEBUG_1                  0x9058
#define SPI_CONFIG_CNTL             0x9100
#define SPI_CONFIG_CNTL_1           0x913C
#define CGTS_TCC_DISABLE            0x9148
#define CGTS_USER_TCC_DISABLE       0x914C
#define TA_CNTL_AUX                 0x9508
#define CC_RB_BACKEND_DISABLE       0x98F4
#define GB_ADDR_CONFIG              0x98F8
#define GB_BACKEND_MAP              0x98FC
#define SMX_SAR_CTL0                0xA008
#define SMX_DC_CTL0                 0xA020
#define CGTS_SYS_TCC_DISABLE        0x3F90
#define CGTS_USER_SYS_TCC_DISABLE   0x3F94
#define RLC_CNTL                    0x3F00
#define RLC_HB_CNTL                 0x3F0C
#define RLC_HB_WPTR_LSB_ADDR        0x3F14
#define RLC_HB_WPTR_MSB_ADDR        0x3F18
#define TN_RLC_SAVE_AND_RESTORE_BASE 0x3F10
#define TN_RLC_CLEAR_STATE_RESTORE_BASE 0x3F20
#define RLC_UCODE_ADDR              0x3F2C
#define RLC_UCODE_DATA              0x3F30
#define RLC_MC_CNTL                 0x3F44
#define RLC_UCODE_CNTL              0x3F48
#define RLC_GFX_INDEX               0x3FC4
#define CP_RB_BASE                  0xC100
#define CP_RB_CNTL                  0xC104
#define   RB_BUFSZ(x)               ((unsigned)(x) << 0)
#define   RB_BLKSZ(x)               ((unsigned)(x) << 8)
#define   RB_NO_UPDATE              (1u << 27)
#define   RB_RPTR_WR_ENA            (1u << 31)
#define CP_RB_RPTR_WR               0xC108
#define CP_RB_RPTR_ADDR             0xC10C
#define CP_RB_RPTR_ADDR_HI          0xC110
#define CP_RB_WPTR                  0xC114
#define CP_INT_CNTL                 0xC124
#define CP_PFP_UCODE_ADDR           0xC150
#define CP_PFP_UCODE_DATA           0xC154
#define CP_ME_RAM_RADDR             0xC158
#define CP_ME_RAM_WADDR             0xC15C
#define CP_ME_RAM_DATA              0xC160
#define CP_DEBUG                    0xC1FC
#define PFP_UCODE_DWORDS            1120          /* (radeon_ucode.h's EVERGREEN_PFP_UCODE_SIZE) */
#define ME_UCODE_DWORDS             1376          /* (EVERGREEN_PM4_UCODE_SIZE) */
#define RLC_UCODE_DWORDS            768           /* (EVERGREEN_RLC_UCODE_SIZE) */

/* the CP's packets */
#define PACKET0(reg, n)             ((0u << 30) | (((unsigned)(reg) >> 2) & 0xFFFF) | (((unsigned)(n) & 0x3FFF) << 16))
#define PACKET2                     0x80000000u
#define PACKET3(op, n)              ((3u << 30) | (((unsigned)(op) & 0xFF) << 8) | (((unsigned)(n) & 0x3FFF) << 16))
#define PACKET3_NOP                 0x10
#define PACKET3_CLEAR_STATE         0x12
#define PACKET3_MODE_CONTROL        0x18
#define PACKET3_CONTEXT_CONTROL     0x28
#define PACKET3_INDEX_TYPE          0x2A
#define PACKET3_DRAW_INDEX_AUTO     0x2D
#define PACKET3_NUM_INSTANCES       0x2F
#define PACKET3_WAIT_REG_MEM        0x3C
#define PACKET3_MEM_WRITE           0x3D
#define PACKET3_CP_DMA              0x41
#define   CP_DMA_CP_SYNC            (1u << 31)
#define PACKET3_SURFACE_SYNC        0x43
#define   SYNC_CB0_DEST_BASE_ENA    (1u << 6)
#define   SYNC_FULL_CACHE_ENA       (1u << 20)
#define   SYNC_TC_ACTION_ENA        (1u << 23)
#define   SYNC_VC_ACTION_ENA        (1u << 24)
#define   SYNC_CB_ACTION_ENA        (1u << 25)
#define   SYNC_SH_ACTION_ENA        (1u << 27)
#define PACKET3_ME_INITIALIZE       0x44
#define PACKET3_EVENT_WRITE         0x46
#define PACKET3_EVENT_WRITE_EOP     0x47
#define   EVENT_TYPE(x)             ((unsigned)(x) << 0)
#define   EVENT_INDEX(x)            ((unsigned)(x) << 8)
#define   CACHE_FLUSH_AND_INV_EVENT_TS 0x14
#define   CACHE_FLUSH_AND_INV_EVENT 0x16
#define   EOP_DATA_SEL(x)           ((unsigned)(x) << 29)
#define   EOP_INT_SEL(x)            ((unsigned)(x) << 24)
#define PACKET3_PREAMBLE_CNTL       0x4A
#define   PREAMBLE_BEGIN_CLEAR_STATE (2u << 28)
#define   PREAMBLE_END_CLEAR_STATE  (3u << 28)
#define PACKET3_SET_CONFIG_REG      0x68
#define   CONFIG_REG_START          0x00008000u
#define PACKET3_SET_CONTEXT_REG     0x69
#define   CONTEXT_REG_START         0x00028000u
#define PACKET3_SET_RESOURCE        0x6D
#define PACKET3_SET_SAMPLER         0x6E
#define PACKET3_SET_CTL_CONST       0x6F

/* context registers (the 3D engine's state, through SET_CONTEXT_REG) */
#define PA_SC_SCREEN_SCISSOR_TL     0x28030
#define PA_SC_WINDOW_SCISSOR_TL     0x28204
#define PA_SC_GENERIC_SCISSOR_TL    0x28240
#define CB_BLEND_RED                0x28414
#define CB_BLEND_ALPHA              0x28420
#define CB_BLEND0_CONTROL           0x28780
#define   BLEND_COLOR_SRC(x)        ((unsigned)(x) << 0)
#define   BLEND_COLOR_DST(x)        ((unsigned)(x) << 8)
#define   BLEND_ALPHA_SRC(x)        ((unsigned)(x) << 16)
#define   BLEND_ALPHA_DST(x)        ((unsigned)(x) << 24)
#define   BLEND_SEPARATE_ALPHA      (1u << 29)
#define   BLEND_ENABLE              (1u << 30)
#define   BF_ZERO                   0
#define   BF_ONE                    1
#define   BF_SRC_ALPHA              4
#define   BF_ONE_MINUS_SRC_ALPHA    5
#define   BF_CONST_ALPHA            0x13
#define   BF_ONE_MINUS_CONST_ALPHA  0x14
#define CB_COLOR_CONTROL            0x28808
#define SQ_PGM_START_PS             0x28840      /* then RESOURCES, RESOURCES_2, EXPORTS */
#define SQ_PGM_START_VS             0x2885C      /* then RESOURCES, RESOURCES_2 */
#define SPI_PS_IN_CONTROL_0         0x286CC
#define CB_COLOR0_BASE              0x28C60      /* (0-7 0x3C apart) */
#define CB_COLOR8_BASE              0x28E40      /* (8-11 0x1C apart) */
#define CB_COLOR0_INFO_FORMAT(x)    ((unsigned)(x) << 2)
#define CB_COLOR0_INFO_ARRAY_MODE(x) ((unsigned)(x) << 8)
#define CB_COLOR0_INFO_SOURCE_FORMAT(x) ((unsigned)(x) << 24)
#define CB_COLOR0_INFO_BLEND_CLAMP  (1u << 19)
#define CB_COLOR0_INFO_SIMPLE_FLOAT (1u << 21)
#define CB_SF_EXPORT_NORM           1            /* (Mesa's EXPORT_4C_16BPC) */
/* CB_COLOR0_ATTRIB (BASE + 0x14): bit 4 the 8x8 tiles' order, 0
   displayable (x0 x1 y0 x2 y1 y2), 1 thin; Mesa sets it for every linear
   render target (evergreen_set_color_surface_common, _buffer); then
   TILE_SPLIT 5-8, NUM_BANKS 10-11, BANK_WIDTH 13-14, BANK_HEIGHT 16-17,
   MACRO_TILE_ASPECT 19-20, FMASK_BANK_HEIGHT 22-23: 2D tiles' only */
#define CB_ATTRIB_NON_DISP_TILING_ORDER (1u << 4)
#define COLOR_8_8_8_8               0x1A
#define ARRAY_LINEAR_GENERAL        0
#define ARRAY_LINEAR_ALIGNED        1
#define ARRAY_1D_TILED_THIN1        2
/* resources and samplers (SET_RESOURCE, SET_SAMPLER: 8 and 3 dwords
   each; a pixel shader's textures from 0, the vertex shader's fetch
   buffers from 176: Linux's 0x580) */
#define TEX_DIM_2D                  1
#define TEX_PITCH(p)                ((((unsigned)(p) >> 3) - 1) << 6)   /* texels, a multiple of 8 */
#define TEX_WIDTH(w)                (((unsigned)(w) - 1) << 18)
#define TEX_HEIGHT(h)               (((unsigned)(h) - 1) << 0)
#define TEX_ARRAY_MODE(x)           ((unsigned)(x) << 28)
#define TEX_DST_SEL(x, y, z, w)     ((unsigned)(x) << 16 | (unsigned)(y) << 19 | (unsigned)(z) << 22 | (unsigned)(w) << 25)
#define SEL_X                       0
#define SEL_Y                       1
#define SEL_Z                       2
#define SEL_W                       3
#define SEL_0                       4
#define SEL_1                       5
#define SEL_MASK                    7
#define TEX_TYPE_VALID_TEXTURE      (2u << 30)
#define TEX_TYPE_VALID_BUFFER       (3u << 30)
#define FMT_8                       0x01
#define FMT_8_8                     0x07
#define FMT_8_8_8_8                 0x1A
#define FMT_32_32_FLOAT             0x1E
#define FMT_32_32_32_32_FLOAT       0x23
#define VTX_STRIDE(x)               ((unsigned)(x) << 8)
#define VTX_SEL(x, y, z, w)         ((unsigned)(x) << 3 | (unsigned)(y) << 6 | (unsigned)(z) << 9 | (unsigned)(w) << 12)
#define SAMPLER_CLAMP_LAST_TEXEL    (2u << 0 | 2u << 3 | 2u << 6)
#define SAMPLER_BILINEAR            (1u << 9 | 1u << 11)
#define DI_PT_RECTLIST              0x11
#define DI_INDEX_SIZE_16_BIT        0
#define DI_SRC_SEL_AUTO_INDEX       2

/* ---- shader instructions (R800 ISA: Mesa's eg_sq.h, r600_isa.c) ---- */
#define CF_INST_NOP                 0x00
#define CF_INST_TC                  0x01       /* a texture clause */
#define CF_INST_VC                  0x02       /* a vertex fetch clause */
#define CF_INST_ALU                 0x08       /* (CF_ALU_WORD1's 4 bits) */
#define CF_INST_EXPORT              0x53
#define CF_INST_EXPORT_DONE         0x54
#define EXPORT_PIXEL                0
#define EXPORT_POS                  1
#define EXPORT_PARAM                2
#define ALU_SRC_GPR(n)              (n)
#define ALU_SRC_0                   0xF8
#define ALU_SRC_1                   0xF9
#define ALU_SRC_0_5                 0xFC
#define ALU_SRC_LITERAL             0xFD
#define ALU_SRC_PARAM(n)            (0x1C0 + (n))
#define OP2_ADD                     0x00
#define OP2_MUL                     0x01
#define OP2_MAX                     0x03
#define OP2_MIN                     0x04
#define OP2_MOV                     0x19
#define OP2_INTERP_XY               0xD6
#define OP2_INTERP_ZW               0xD7
#define OP3_MULADD                  0x14       /* (Evergreen's: r600's is 0x10) */
#define OP3_CNDE                    0x19
#define OP3_CNDGE                   0x1B
#define TEX_INST_SAMPLE             0x10

#endif
