/*
 * uvd_msg.h: the UVD's message (create, decode, destroy) and its H.264
 * part, as Mesa lays them out: src/gallium/drivers/r600/radeon_uvd.h
 * (Copyright 2011 Advanced Micro Devices, Inc., Christian König; MIT:
 * "Permission is hereby granted, free of charge, to any person obtaining
 * a copy of this software..."), its ruvd_msg and ruvd_h264 (the other
 * codecs' parts left out: the union keeps its size, 768 words). The
 * whole message is 3556 bytes (0xde4), as Linux's radeon_uvd.c's dummy
 * create message says it.
 */

#ifndef UVD_MSG_H
#define UVD_MSG_H

#include <stdint.h>

/* the commands to the VCPU (GPCOM_VCPU_CMD, shifted left by 1) */
#define RUVD_CMD_MSG_BUFFER             0x00000000
#define RUVD_CMD_DPB_BUFFER             0x00000001
#define RUVD_CMD_DECODING_TARGET_BUFFER 0x00000002
#define RUVD_CMD_FEEDBACK_BUFFER        0x00000003
#define RUVD_CMD_BITSTREAM_BUFFER       0x00000100

#define RUVD_MSG_CREATE  0
#define RUVD_MSG_DECODE  1
#define RUVD_MSG_DESTROY 2

#define RUVD_CODEC_H264  0x00000000

#define RUVD_TILE_LINEAR       0x00000000
#define RUVD_ARRAY_MODE_LINEAR 0x00000000

#define RUVD_BANK_WIDTH(x)              ((x) << 0)
#define RUVD_BANK_HEIGHT(x)             ((x) << 3)
#define RUVD_MACRO_TILE_ASPECT_RATIO(x) ((x) << 6)
#define RUVD_NUM_BANKS(x)               ((x) << 9)

#define RUVD_H264_PROFILE_BASELINE 0x00000000
#define RUVD_H264_PROFILE_MAIN     0x00000001
#define RUVD_H264_PROFILE_HIGH     0x00000002

struct ruvd_mvc_element {
  uint16_t viewOrderIndex;
  uint16_t viewId;
  uint16_t numOfAnchorRefsInL0;
  uint16_t viewIdOfAnchorRefsInL0[15];
  uint16_t numOfAnchorRefsInL1;
  uint16_t viewIdOfAnchorRefsInL1[15];
  uint16_t numOfNonAnchorRefsInL0;
  uint16_t viewIdOfNonAnchorRefsInL0[15];
  uint16_t numOfNonAnchorRefsInL1;
  uint16_t viewIdOfNonAnchorRefsInL1[15];
};

struct ruvd_h264 {
  uint32_t profile;
  uint32_t level;
  uint32_t sps_info_flags;
  uint32_t pps_info_flags;
  uint8_t chroma_format;
  uint8_t bit_depth_luma_minus8;
  uint8_t bit_depth_chroma_minus8;
  uint8_t log2_max_frame_num_minus4;
  uint8_t pic_order_cnt_type;
  uint8_t log2_max_pic_order_cnt_lsb_minus4;
  uint8_t num_ref_frames;
  uint8_t reserved_8bit;
  int8_t pic_init_qp_minus26;
  int8_t pic_init_qs_minus26;
  int8_t chroma_qp_index_offset;
  int8_t second_chroma_qp_index_offset;
  uint8_t num_slice_groups_minus1;
  uint8_t slice_group_map_type;
  uint8_t num_ref_idx_l0_active_minus1;
  uint8_t num_ref_idx_l1_active_minus1;
  uint16_t slice_group_change_rate_minus1;
  uint16_t reserved_16bit_1;
  uint8_t scaling_list_4x4[6][16];
  uint8_t scaling_list_8x8[2][64];
  uint32_t frame_num;
  uint32_t frame_num_list[16];
  int32_t curr_field_order_cnt_list[2];
  int32_t field_order_cnt_list[16][2];
  uint32_t decoded_pic_idx;
  uint32_t curr_pic_ref_frame_num;
  uint8_t ref_frame_list[16];
  uint32_t reserved[122];
  struct {
    uint32_t numViews;
    uint32_t viewId0;
    struct ruvd_mvc_element mvcElements[1];
  } mvc;
};

struct ruvd_msg {
  uint32_t size;
  uint32_t msg_type;
  uint32_t stream_handle;
  uint32_t status_report_feedback_number;
  union {
    struct {
      uint32_t stream_type;
      uint32_t session_flags;
      uint32_t asic_id;
      uint32_t width_in_samples;
      uint32_t height_in_samples;
      uint32_t dpb_buffer;
      uint32_t dpb_size;
      uint32_t dpb_model;
      uint32_t version_info;
    } create;
    struct {
      uint32_t stream_type;
      uint32_t decode_flags;
      uint32_t width_in_samples;
      uint32_t height_in_samples;
      uint32_t dpb_buffer;
      uint32_t dpb_size;
      uint32_t dpb_model;
      uint32_t dpb_reserved;
      uint32_t db_offset_alignment;
      uint32_t db_pitch;
      uint32_t db_tiling_mode;
      uint32_t db_array_mode;
      uint32_t db_field_mode;
      uint32_t db_surf_tile_config;
      uint32_t db_aligned_height;
      uint32_t db_reserved;
      uint32_t use_addr_macro;
      uint32_t bsd_buffer;
      uint32_t bsd_size;
      uint32_t pic_param_buffer;
      uint32_t pic_param_size;
      uint32_t mb_cntl_buffer;
      uint32_t mb_cntl_size;
      uint32_t dt_buffer;
      uint32_t dt_pitch;
      uint32_t dt_tiling_mode;
      uint32_t dt_array_mode;
      uint32_t dt_field_mode;
      uint32_t dt_luma_top_offset;
      uint32_t dt_luma_bottom_offset;
      uint32_t dt_chroma_top_offset;
      uint32_t dt_chroma_bottom_offset;
      uint32_t dt_surf_tile_config;
      uint32_t dt_uv_surf_tile_config;
      uint32_t dt_wa_chroma_top_offset;
      uint32_t dt_wa_chroma_bottom_offset;
      uint32_t reserved[16];
      union {
        struct ruvd_h264 h264;
        uint32_t info[768];
      } codec;
      uint8_t extension_support;
      uint8_t reserved_8bit_1;
      uint8_t reserved_8bit_2;
      uint8_t reserved_8bit_3;
      uint32_t extension_reserved[64];
    } decode;
  } body;
};

_Static_assert(sizeof(struct ruvd_msg) == 0xde4, "ruvd_msg: 3556 bytes, as Linux's create message says");

#endif
