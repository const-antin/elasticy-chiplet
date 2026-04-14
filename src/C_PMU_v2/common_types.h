// common_types.h -- shared BSV/C compile-time parameters
// Included by both C (via #include) and BSV (via Parameters.bsv #include)
#pragma once

// Grid and tile dimensions
#define TILE_SIZE_C   16
#define SETS_C        128
#define FRPS_C        8
#define NUM_PMUS_C    2
#define SCALAR_C      16
#define STOP_TOKEN_C  8

// BDPI message widths
#define CMsgBitsWidth_C         416
#define NOC_CH_HEADER_WORDS_C   15

// StorageLocation packed bit widths (shared by BSV and C)
#define LOC_KIND_BITS_C   1
#define LOC_X_BITS_C      8
#define LOC_Y_BITS_C      8
#define LOC_SET_BITS_C    16
#define LOC_IDX_BITS_C    16
#define LOC_PACKED_BITS_C (LOC_KIND_BITS_C + LOC_X_BITS_C + LOC_Y_BITS_C + LOC_SET_BITS_C + LOC_IDX_BITS_C)

// Off-chip storage dimensions (may differ from on-chip)
#define OFFCHIP_FRPS_C  8
#define OFFCHIP_SETS_C  1024

// BFS depth for space allocation
#define BFS_DEPTH_C     2

// Off-chip read latency (cycles)
#define OFFCHIP_LATENCY_C  4
 
