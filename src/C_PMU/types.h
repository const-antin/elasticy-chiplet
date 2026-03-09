// types.h ----------------------------------------------------
#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include "common_types.h"

// Global print gate: set to 1 to enable debug/trace printing, 0 to silence.
#ifndef PMU_PRINT_ENABLED
#define PMU_PRINT_ENABLED 1
#endif

#if PMU_PRINT_ENABLED
#define PMU_PRINTF(...) printf(__VA_ARGS__)
#define PMU_FPRINTF(stream, ...) fprintf(stream, __VA_ARGS__)
#define PMU_FFLUSH(stream) fflush(stream)
#else
#define PMU_PRINTF(...) ((void)0)
#define PMU_FPRINTF(stream, ...) ((void)0)
#define PMU_FFLUSH(stream) ((void)0)
#endif

// Shared definitions
#define TILE_SIZE TILE_SIZE_C
#define SETS SETS_C
#define FRPS FRPS_C
// #define SETS 256
// #define FRPS 16
#define NUM_PMUS NUM_PMUS_C
#define CMsgBitsWidth CMsgBitsWidth_C
#define NOC_CH_HEADER_WORDS NOC_CH_HEADER_WORDS_C
// #define SCALAR SCALAR_C
// #define STOP_TOKEN STOP_TOKEN_C

// Only defined in C
#define MAX_ENTRIES (SETS*FRPS)
#define BFS_DEPTH 2
#define ST_VAL(stop) ((stop).st)

#define PMU_PREFIX "[PMU %d, %d] at cycle %d: "
#define PMU_COORDS(p) (p)->coords.x, (p)->coords.y, (p)->cycle

enum { N=0, S=1, W=2, E=3, DIRS=4, DIR_NONE=-1 };

typedef uint32_t TokID;

typedef struct { int x, y; } Coords;
typedef struct { int16_t set, frame; Coords coords; } StorageAddr;

typedef enum {
  MSG_DATA, MSG_TOKEN, MSG_END,
  MSG_REQ_SPACE, MSG_RSP_SPACE_YES, MSG_RSP_SPACE_NO, MSG_DEALLOC,
  MSG_STORE, MSG_LOAD, MSG_REQ_LOAD, MSG_UPD_NEXT, MSG_MEM_READ,
  MSG_REQ_SPACE_BFS, MSG_RSP_SPACE_BFS_YES, MSG_RSP_SPACE_BFS_NO,
  MSG_DEALLOC_WALK_REQ, MSG_DEALLOC_WALK_RET,
  MSG_DEALLOC_TOKEN,
} MsgTag;

typedef struct { int8_t st; /* stop token bits */ } StopToken;
typedef struct { /* opaque tile */ uint16_t word[TILE_SIZE * TILE_SIZE]; } Tile;

typedef struct { StorageAddr loc; bool deallocate; TokID token; } RequestStorageAddr;
typedef struct { Tile t; StopToken st; } TaggedTile;
typedef struct { TaggedTile data; StorageAddr loc; /* maybe */ bool has_next; StorageAddr next; } DataWithNext;

typedef struct {
    StorageAddr addr;
    bool deallocate;
    StopToken st;
    TokID orig_token;
    Coords requestor;
} LoadState;

typedef enum { MR_FromReq, MR_FromLoadSelf, MR_FromLoadServe } MRKind;

typedef struct {
    bool taken;
    MRKind kind;
    StorageAddr loc;
    bool deallocate;          // for FromReq / FromLoad*
    StopToken st;             // only for FromLoadSelf (to compute out_rank on last)
    Coords requestor;         // only for FromReq (which neighbor requested)
    TokID token;        // only for FromLoadServe (original st from mem, to forward to neighbor)
    bool serve_has_next;      // only for MR_FromReq: chain-continuation decided at serve time
    StorageAddr serve_next;   // only for MR_FromReq: next address decided at serve time
} MemReadPort;

typedef struct {
    MsgTag tag;
    Coords origin;
    Coords target;
    union {
        struct { Tile t; StopToken st; } data;                 // MSG_DATA
        struct { TokID id; bool deallocate; StopToken st; } tk;// MSG_TOKEN
        RequestStorageAddr req;                                // MSG_REQ_LOAD / MSG_REQ_SPACE
        StorageAddr loc;                                       // MSG_RSP_SPACE_YES / MSG_DEALLOC
        DataWithNext dw;                                       // MSG_STORE / MSG_LOAD (payload)
        struct { StorageAddr prev, next; } upd;                // MSG_UPD_NEXT
        MemReadPort mem_read;                                  // MSG_MEM_READ
    };
    int current_depth;                                     // MSG_REQ_SPACE
    bool has_next;                                        // MSG_DEALLOC_WALK_RET
} Message;

// StopToken equality
static inline bool stoptoken_eq(const StopToken* a, const StopToken* b) {
    return a->st == b->st;
}

// Coordinate equality
static inline bool coords_eq(const Coords* a, const Coords* b) {
    return a->x == b->x && a->y == b->y;
}

// Tile equality  
static inline bool tile_eq(const Tile* a, const Tile* b) {
    for (int i = 0; i < TILE_SIZE * TILE_SIZE; i++) {
        if (a->word[i] != b->word[i]) {
            return false;
        }
    }
    return true;
}

// TaggedTile equality (bonus)
static inline bool tagged_tile_eq(const TaggedTile* a, const TaggedTile* b) {
    return stoptoken_eq(&a->st, &b->st) && tile_eq(&a->t, &b->t);
}

// StorageAddr equality (also useful)
static inline bool storage_addr_eq(const StorageAddr* a, const StorageAddr* b) {
    return a->set == b->set && 
           a->frame == b->frame && 
           a->coords.x == b->coords.x && 
           a->coords.y == b->coords.y;
}

static inline int opposite_dir(int d) {
    switch(d) {
        case N: return S;
        case S: return N; 
        case W: return E;
        case E: return W;
        default: return DIR_NONE;
    }
}
