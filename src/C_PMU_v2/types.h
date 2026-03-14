// types.h -- core C types for the PMU v2 memory system
#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <assert.h>
#include "common_types.h"
#include "option.h"

// ---------------------------------------------------------------------------
// Compile-time constants (derived from common_types.h)
// ---------------------------------------------------------------------------
#define TILE_SIZE       TILE_SIZE_C
#define SETS            SETS_C
#define FRPS            FRPS_C
#define NUM_PMUS_X      NUM_PMUS_C
#define NUM_PMUS_Y      NUM_PMUS_C
#define BFS_DEPTH       BFS_DEPTH_C
#define OFFCHIP_FRPS    OFFCHIP_FRPS_C
#define OFFCHIP_SETS    OFFCHIP_SETS_C
#define OFFCHIP_LATENCY OFFCHIP_LATENCY_C

#define LOC_KIND_BITS   LOC_KIND_BITS_C
#define LOC_X_BITS      LOC_X_BITS_C
#define LOC_Y_BITS      LOC_Y_BITS_C
#define LOC_SET_BITS    LOC_SET_BITS_C
#define LOC_IDX_BITS    LOC_IDX_BITS_C

// ---------------------------------------------------------------------------
// Debug printing
// ---------------------------------------------------------------------------
#ifndef PMU_PRINT_ENABLED
#define PMU_PRINT_ENABLED 1
#endif

#if PMU_PRINT_ENABLED
#define PMU_PRINTF(...) printf(__VA_ARGS__)
#else
#define PMU_PRINTF(...) ((void)0)
#endif

#define PMU_PREFIX "[PMU %u,%u] @%u: "
#define PMU_COORDS(p) (p)->x, (p)->y, (p)->cycle

// ---------------------------------------------------------------------------
// Directions
// ---------------------------------------------------------------------------
enum { DIR_N = 0, DIR_S = 1, DIR_W = 2, DIR_E = 3, DIRS = 4, DIR_NONE = -1 };

// ---------------------------------------------------------------------------
// StorageLocation -- unified address for on-chip and off-chip storage
// All fields unsigned. No negative sentinels.
// ---------------------------------------------------------------------------
typedef enum { LOC_ONCHIP = 0, LOC_OFFCHIP = 1 } LocKind;

typedef struct {
    LocKind  kind;
    uint16_t x, y;
    uint16_t set;
    uint16_t idx;
} StorageLocation;

DEFINE_OPTION(StorageLocation, OptStorageLocation)

typedef StorageLocation Token;

static inline bool loc_eq(StorageLocation a, StorageLocation b) {
    return a.kind == b.kind && a.x == b.x && a.y == b.y
        && a.set == b.set && a.idx == b.idx;
}

static inline bool loc_is_local(const StorageLocation* loc, uint16_t px, uint16_t py) {
    return loc->x == px && loc->y == py;
}

static inline StorageLocation make_loc(LocKind kind, uint16_t x, uint16_t y,
                                       uint16_t set, uint16_t idx) {
    return (StorageLocation){ .kind = kind, .x = x, .y = y, .set = set, .idx = idx };
}

// ---------------------------------------------------------------------------
// Packed encoding for BDPI boundary (64 bits)
//   bit 63      : valid (for OptStorageLocation)
//   bits [0]    : kind
//   bits [8:1]  : x
//   bits [16:9] : y
//   bits [32:17]: set
//   bits [48:33]: idx
//   bits [62:49]: reserved
// ---------------------------------------------------------------------------
static inline uint64_t pack_loc(StorageLocation a) {
    return ((uint64_t)(a.kind & 1))
         | ((uint64_t)a.x   << LOC_KIND_BITS)
         | ((uint64_t)a.y   << (LOC_KIND_BITS + LOC_X_BITS))
         | ((uint64_t)a.set << (LOC_KIND_BITS + LOC_X_BITS + LOC_Y_BITS))
         | ((uint64_t)a.idx << (LOC_KIND_BITS + LOC_X_BITS + LOC_Y_BITS + LOC_SET_BITS));
}

static inline StorageLocation unpack_loc(uint64_t w) {
    return (StorageLocation){
        .kind = (LocKind)(w & 1),
        .x    = (uint16_t)((w >> LOC_KIND_BITS) & ((1u << LOC_X_BITS) - 1)),
        .y    = (uint16_t)((w >> (LOC_KIND_BITS + LOC_X_BITS)) & ((1u << LOC_Y_BITS) - 1)),
        .set  = (uint16_t)((w >> (LOC_KIND_BITS + LOC_X_BITS + LOC_Y_BITS)) & ((1u << LOC_SET_BITS) - 1)),
        .idx  = (uint16_t)((w >> (LOC_KIND_BITS + LOC_X_BITS + LOC_Y_BITS + LOC_SET_BITS)) & ((1u << LOC_IDX_BITS) - 1)),
    };
}

static inline uint64_t pack_opt_loc(OptStorageLocation o) {
    if (!o.valid) return 0;
    return pack_loc(o.value) | (1ULL << 63);
}

static inline OptStorageLocation unpack_opt_loc(uint64_t w) {
    if (!(w >> 63)) return NONE(OptStorageLocation);
    return SOME(OptStorageLocation, unpack_loc(w & ~(1ULL << 63)));
}

// ---------------------------------------------------------------------------
// Tile and StopToken
// ---------------------------------------------------------------------------
typedef struct { uint16_t word[TILE_SIZE * TILE_SIZE]; } Tile;
typedef struct { int8_t st; } StopToken;
typedef struct { Tile t; StopToken st; } TaggedTile;

static inline bool tile_eq(const Tile* a, const Tile* b) {
    return memcmp(a, b, sizeof(Tile)) == 0;
}

// ---------------------------------------------------------------------------
// StopToken / Rank processing
// ---------------------------------------------------------------------------
typedef struct { StopToken new_st; bool emit; } StopEval;

static inline StopEval processStopToken(StopToken st, StopToken rank) {
    if (st.st >= rank.st)
        return (StopEval){ .new_st = { (int8_t)(st.st - rank.st) }, .emit = true };
    return (StopEval){ .new_st = st, .emit = false };
}

// ---------------------------------------------------------------------------
// NextKind -- chain metadata per frame (replaces next_valid + early_exit_frame)
// ---------------------------------------------------------------------------
typedef enum {
    NEXT_PENDING,   // allocated but not yet written
    NEXT_NONE,      // chain tail (written, no successor)
    NEXT_FRAME,     // successor at (set, idx+1)
    NEXT_SET        // successor at next_ptr[set] (cross-set, even mid-set)
} NextKind;

// ---------------------------------------------------------------------------
// Message types for inter-PMU communication
// ---------------------------------------------------------------------------
typedef enum {
    MSG_DATA,           // tile data (BSV -> C via data_in)
    MSG_TOKEN,          // token (BSV -> C via token_in)
    MSG_END,            // end-of-stream marker

    MSG_REQ_SPACE,      // BFS: request free set from neighbor
    MSG_RSP_SPACE_YES,  // BFS: neighbor offers a set
    MSG_RSP_SPACE_NO,   // BFS: neighbor has no space

    MSG_STORE,          // tile data for neighbor storage (via NoC)
    MSG_LOAD,           // load response with tile (via NoC)
    MSG_REQ_LOAD,       // load request to neighbor (via TransitLink)

    MSG_DEALLOC,        // free a set on neighbor PMU
    MSG_UPD_NEXT,       // update next_kind/next_ptr on neighbor PMU
} MsgTag;

// Unified message for internal FIFOs and TransitLinks
typedef struct {
    MsgTag tag;

    // Origin / target PMU coordinates
    uint16_t origin_x, origin_y;
    uint16_t target_x, target_y;

    // Payload (union saves space)
    union {
        // MSG_DATA
        struct { TaggedTile data; } tile_msg;

        // MSG_TOKEN
        struct { StorageLocation head; StopToken st; bool dealloc; } token_msg;

        // MSG_STORE / MSG_LOAD
        struct {
            TaggedTile data;
            StorageLocation loc;
            OptStorageLocation next;
        } store_load;

        // MSG_REQ_LOAD
        struct { StorageLocation loc; bool dealloc; StopToken st; uint32_t epoch; } req_load;

        // MSG_REQ_SPACE / MSG_RSP_SPACE_YES
        struct { StorageLocation loc; int depth; } space;

        // MSG_DEALLOC
        struct { StorageLocation loc; } dealloc_msg;

        // MSG_UPD_NEXT
        struct { StorageLocation prev; StorageLocation next; } upd;
    };

    int current_depth;
    uint32_t epoch;
} Message;

// ---------------------------------------------------------------------------
// Direction helpers
// ---------------------------------------------------------------------------
static inline int opposite_dir(int d) {
    switch (d) {
        case DIR_N: return DIR_S;
        case DIR_S: return DIR_N;
        case DIR_W: return DIR_E;
        case DIR_E: return DIR_W;
        default:    return DIR_NONE;
    }
}

static inline int routing_direction(uint16_t from_x, uint16_t from_y,
                                    uint16_t to_x, uint16_t to_y) {
    if (to_y > from_y) return DIR_N;
    if (to_y < from_y) return DIR_S;
    if (to_x > from_x) return DIR_E;
    if (to_x < from_x) return DIR_W;
    return DIR_NONE;
}
