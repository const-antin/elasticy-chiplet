// pmu.h -- PMU struct, wire ports, load buffer, double-buffering macros
#pragma once
#include "types.h"
#include "fifo.h"
#include "freelist.h"

// ---------------------------------------------------------------------------
// CPortMsg -- wire format at the BSV/C boundary (matches BSV CPortMsg)
// ---------------------------------------------------------------------------
#pragma pack(push, 1)
typedef struct {
    uint32_t tag;       // 0=C_DATA, 1=C_TOKEN, 2=C_END
    uint64_t loc_bits;  // packed StorageLocation (for TOKEN)
    int32_t  st;        // StopToken
    uint32_t dealloc;   // 0/1 (for TOKEN)
    Tile     tile;      // tile data (for DATA)
} CPortMsg;
#pragma pack(pop)

// ---------------------------------------------------------------------------
// WirePort -- same-tick handshake between BSV and C
// ---------------------------------------------------------------------------
typedef struct {
    bool     has_data;
    bool     accepted;
    CPortMsg payload;
} WirePort;

// ---------------------------------------------------------------------------
// TokenOut -- pending token output
// ---------------------------------------------------------------------------
typedef struct {
    StorageLocation head;
    StopToken       st;
} TokenOut;

DEFINE_OPTION(TokenOut, OptTokenOut)

// ---------------------------------------------------------------------------
// Load buffer entry
// ---------------------------------------------------------------------------
typedef struct {
    TaggedTile          data;
    StorageLocation     loc;
    OptStorageLocation  next;       // None = tail of stream
    uint32_t            epoch;
    bool                dealloc;
} LoadBufEntry;

#ifndef LOAD_BUF_CAP
#define LOAD_BUF_CAP FRPS
#endif

typedef struct {
    LoadBufEntry entries[LOAD_BUF_CAP];
    int h, t, n;
} LoadBuffer;

static inline void lbuf_init(LoadBuffer* b) { b->h = b->t = b->n = 0; }
static inline bool lbuf_empty(const LoadBuffer* b) { return b->n == 0; }
static inline bool lbuf_full(const LoadBuffer* b)  { return b->n == LOAD_BUF_CAP; }

static inline bool lbuf_peek(const LoadBuffer* b, LoadBufEntry* e) {
    if (lbuf_empty(b)) return false;
    *e = b->entries[b->h];
    return true;
}

static inline void lbuf_deq(LoadBuffer* b) {
    assert(!lbuf_empty(b));
    b->h = (b->h + 1) % LOAD_BUF_CAP;
    b->n--;
}

static inline void lbuf_enq(LoadBuffer* b, LoadBufEntry e) {
    assert(!lbuf_full(b));
    b->entries[b->t] = e;
    b->t = (b->t + 1) % LOAD_BUF_CAP;
    b->n++;
}

// ---------------------------------------------------------------------------
// Off-chip storage
// ---------------------------------------------------------------------------
typedef struct {
    TaggedTile       mem[OFFCHIP_SETS][OFFCHIP_FRPS];
    NextKind         next_kind[OFFCHIP_SETS][OFFCHIP_FRPS];
    StorageLocation  next_ptr[OFFCHIP_SETS];
    SetFreeList      freelist;

    // Pipeline read state
    bool     read_active;
    uint32_t read_latency_remaining;
    StorageLocation read_loc;
    uint32_t read_epoch;
    bool     read_dealloc;
    StopToken read_input_st;
} OffChipStorage;

// ---------------------------------------------------------------------------
// Registered state -- double-buffered (cur/next) with write mask
// ---------------------------------------------------------------------------
#define PMU_REG_FIELDS(X) \
    X(OptStorageLocation, last_written)       \
    X(OptStorageLocation, next_pending_load)  \
    X(OptTokenOut,        pending_token_out)  \
    X(OptStorageLocation, next_free)          \
    X(OptStorageLocation, head)               \
    X(bool,               load_issued)        \
    X(bool,               space_req_in_flight) \
    X(int,                num_space_reqs)     \
    X(StopToken,          input_token_st)     \
    X(bool,               input_token_dealloc) \
    X(uint32_t,           rr_space)

typedef struct {
    #define X(T, F) T F;
    PMU_REG_FIELDS(X)
    #undef X
} PMURegs;

typedef struct {
    #define X(T, F) bool F##_set;
    PMU_REG_FIELDS(X)
    #undef X
} PMUMask;

// Wire fields: intra-tick forwarding (read via NOW_VAL)
// Names MUST match the corresponding PMU_REG_FIELDS entries for NOW_VAL fallback
#define PMU_WIRE_FIELDS(X) \
    X(OptStorageLocation, next_free)          \
    X(bool,               space_req_in_flight) \
    X(int,                num_space_reqs)

typedef struct {
    #define X(T, F) T F;
    PMU_WIRE_FIELDS(X)
    #undef X
} PMUWires;

typedef struct {
    #define X(T, F) bool F##_valid;
    PMU_WIRE_FIELDS(X)
    #undef X
} PMUWireValid;

// PMU_SET: write a register (asserts no double-write)
#define PMU_SET(p, field, value) do { \
    assert(!(p)->mask.field##_set && "PMU_SET: double write to " #field); \
    (p)->next.field = (value); \
    (p)->mask.field##_set = true; \
} while (0)

#define PMU_GET(p, field) ((p)->cur.field)

// WIRE_SET / NOW_VAL: intra-tick forwarding
#define WIRE_SET(p, field, value) do { \
    (p)->wires.field = (value); \
    (p)->wire_valid.field##_valid = true; \
} while (0)

#define NOW_VAL(p, field) \
    ((p)->wire_valid.field##_valid ? (p)->wires.field : PMU_GET(p, field))

// ---------------------------------------------------------------------------
// Internal staging registers (filled by accept_inputs, read by store/load)
// ---------------------------------------------------------------------------
typedef struct {
    bool        has_data;
    TaggedTile  data;
} StagedData;

typedef struct {
    bool             has_token;
    StorageLocation  head;
    StopToken        st;
    bool             dealloc;
} StagedToken;

// ---------------------------------------------------------------------------
// MetaWriteBuf -- staged link updates, applied during commit
// ---------------------------------------------------------------------------
typedef struct {
    StorageLocation prev;
    StorageLocation next_loc;
    NextKind        kind;       // NEXT_FRAME or NEXT_SET
} LinkUpd;

#ifndef PMU_MAX_META_WRITES
#define PMU_MAX_META_WRITES 64
#endif

typedef struct {
    LinkUpd buf[PMU_MAX_META_WRITES];
    int n;
} MetaWriteBuf;

// ---------------------------------------------------------------------------
// PMU stats
// ---------------------------------------------------------------------------
typedef struct {
    uint64_t tiles_stored;
    uint64_t tiles_loaded;
    uint64_t tokens_emitted;
    uint64_t tokens_consumed;
    uint64_t sets_allocated;
    uint64_t sets_freed;
    uint64_t stale_discards;
} PMUStats;

// ---------------------------------------------------------------------------
// PMU -- main struct
// ---------------------------------------------------------------------------
typedef struct {
    // Identity
    uint16_t x, y;
    uint32_t rank;
    uint32_t epoch;
    uint32_t cycle;

    // Double-buffered registers
    PMURegs      cur;
    PMURegs      next;
    PMUMask      mask;
    PMUWires     wires;
    PMUWireValid wire_valid;

    // Wire+ack boundary (BSV <-> C) -- single point of contact
    WirePort data_in;
    WirePort token_in;
    WirePort data_out;
    WirePort token_out;

    // Internal staging (filled by accept_inputs)
    StagedData  staged_data;
    StagedToken staged_token;

    // C TransitLink ports
    Fifo in_req_space[DIRS],  out_req_space[DIRS];
    Fifo in_rsp_space[DIRS],  out_rsp_space[DIRS];
    Fifo in_dealloc[DIRS],    out_dealloc[DIRS];
    Fifo in_upd[DIRS],        out_upd[DIRS];
    Fifo in_req_data[DIRS],   out_req_data[DIRS];
    bool has_nb[DIRS];

    // BSV NoC port (tile-carrying messages only)
    Fifo noc_in;
    Fifo noc_out;

    // On-chip storage
    TaggedTile       mem[SETS][FRPS];
    NextKind         next_kind[SETS][FRPS];
    StorageLocation  next_ptr[SETS];

    // Allocation
    SetFreeList freelist;

    // Load buffer
    LoadBuffer load_buf;

    // Off-chip
    OffChipStorage offchip;

    // Staged metadata writes
    MetaWriteBuf upd_buf;

    // Stats
    PMUStats stats;

    // Free-space response tracking for BFS forwarding
    int  free_space_response_dir;
    bool free_space_needs_resp;
    int  space_resps_pending;

    // Deferred remote dealloc (when out_dealloc FIFO was full during check_ack)
    bool     pending_remote_dealloc;
    Message  pending_dealloc_msg;
} PMU;

// ---------------------------------------------------------------------------
// Chain walking helpers
// ---------------------------------------------------------------------------
static inline bool is_chain_pending(const PMU* p, StorageLocation loc) {
    if (loc.kind == LOC_OFFCHIP)
        return p->offchip.next_kind[loc.set][loc.idx] == NEXT_PENDING;
    return p->next_kind[loc.set][loc.idx] == NEXT_PENDING;
}

static inline bool is_chain_tail(const PMU* p, StorageLocation loc) {
    if (loc.kind == LOC_OFFCHIP)
        return p->offchip.next_kind[loc.set][loc.idx] == NEXT_NONE;
    return p->next_kind[loc.set][loc.idx] == NEXT_NONE;
}

static inline NextKind get_next_kind(const PMU* p, StorageLocation loc) {
    if (loc.kind == LOC_OFFCHIP)
        return p->offchip.next_kind[loc.set][loc.idx];
    return p->next_kind[loc.set][loc.idx];
}

static inline StorageLocation next_addr_in_chain(const PMU* p, StorageLocation loc) {
    NextKind nk = get_next_kind(p, loc);
    if (nk == NEXT_SET) {
        if (loc.kind == LOC_OFFCHIP)
            return p->offchip.next_ptr[loc.set];
        return p->next_ptr[loc.set];
    }
    // NEXT_FRAME: advance within set
    return make_loc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
}

// Stage a link update (applied during commit)
static inline void pmu_stage_link(PMU* p, StorageLocation prev,
                                  StorageLocation next_loc, NextKind kind) {
    assert(p->upd_buf.n < PMU_MAX_META_WRITES);
    p->upd_buf.buf[p->upd_buf.n++] = (LinkUpd){ prev, next_loc, kind };
}

// Reset a set's metadata (for deallocation)
static inline void pmu_reset_set_metadata(PMU* p, uint16_t set, LocKind kind) {
    if (kind == LOC_OFFCHIP) {
        for (int i = 0; i < OFFCHIP_FRPS; ++i)
            p->offchip.next_kind[set][i] = NEXT_PENDING;
    } else {
        for (int i = 0; i < FRPS; ++i)
            p->next_kind[set][i] = NEXT_PENDING;
    }
}

// ---------------------------------------------------------------------------
// Message constructors
// ---------------------------------------------------------------------------
static inline Message msg_data(uint16_t ox, uint16_t oy, TaggedTile d) {
    Message m = {0};
    m.tag = MSG_DATA;
    m.origin_x = ox; m.origin_y = oy;
    m.tile_msg.data = d;
    return m;
}

static inline Message msg_token(uint16_t ox, uint16_t oy,
                                StorageLocation head, StopToken st, bool dealloc) {
    Message m = {0};
    m.tag = MSG_TOKEN;
    m.origin_x = ox; m.origin_y = oy;
    m.token_msg.head = head;
    m.token_msg.st = st;
    m.token_msg.dealloc = dealloc;
    return m;
}

static inline Message msg_store(uint16_t ox, uint16_t oy,
                                StorageLocation loc, TaggedTile data,
                                OptStorageLocation next,
                                uint16_t tx, uint16_t ty) {
    Message m = {0};
    m.tag = MSG_STORE;
    m.origin_x = ox; m.origin_y = oy;
    m.target_x = tx; m.target_y = ty;
    m.store_load.data = data;
    m.store_load.loc = loc;
    m.store_load.next = next;
    return m;
}

static inline Message msg_load(uint16_t ox, uint16_t oy,
                               StorageLocation loc, TaggedTile data,
                               OptStorageLocation next,
                               uint16_t tx, uint16_t ty, uint32_t epoch) {
    Message m = {0};
    m.tag = MSG_LOAD;
    m.origin_x = ox; m.origin_y = oy;
    m.target_x = tx; m.target_y = ty;
    m.store_load.data = data;
    m.store_load.loc = loc;
    m.store_load.next = next;
    m.epoch = epoch;
    return m;
}

static inline Message msg_req_space(uint16_t ox, uint16_t oy) {
    Message m = {0};
    m.tag = MSG_REQ_SPACE;
    m.origin_x = ox; m.origin_y = oy;
    m.current_depth = 1;
    return m;
}

static inline Message msg_rsp_yes(uint16_t ox, uint16_t oy, StorageLocation loc) {
    Message m = {0};
    m.tag = MSG_RSP_SPACE_YES;
    m.origin_x = ox; m.origin_y = oy;
    m.space.loc = loc;
    return m;
}

static inline Message msg_rsp_no(uint16_t ox, uint16_t oy) {
    Message m = {0};
    m.tag = MSG_RSP_SPACE_NO;
    m.origin_x = ox; m.origin_y = oy;
    return m;
}

static inline Message msg_dealloc(uint16_t ox, uint16_t oy, StorageLocation loc,
                                  uint16_t tx, uint16_t ty) {
    Message m = {0};
    m.tag = MSG_DEALLOC;
    m.origin_x = ox; m.origin_y = oy;
    m.target_x = tx; m.target_y = ty;
    m.dealloc_msg.loc = loc;
    return m;
}

static inline Message msg_upd_next(uint16_t ox, uint16_t oy,
                                   StorageLocation prev, StorageLocation next_loc,
                                   uint16_t tx, uint16_t ty) {
    Message m = {0};
    m.tag = MSG_UPD_NEXT;
    m.origin_x = ox; m.origin_y = oy;
    m.target_x = tx; m.target_y = ty;
    m.upd.prev = prev;
    m.upd.next = next_loc;
    return m;
}

static inline Message msg_req_load(uint16_t ox, uint16_t oy,
                                   StorageLocation loc, bool dealloc,
                                   StopToken st, uint32_t epoch,
                                   uint16_t tx, uint16_t ty) {
    Message m = {0};
    m.tag = MSG_REQ_LOAD;
    m.origin_x = ox; m.origin_y = oy;
    m.target_x = tx; m.target_y = ty;
    m.req_load.loc = loc;
    m.req_load.dealloc = dealloc;
    m.req_load.st = st;
    m.req_load.epoch = epoch;
    return m;
}

// ---------------------------------------------------------------------------
// PMU API (implemented in pmu.c)
// ---------------------------------------------------------------------------
void pmu_init_v2(PMU* p, uint16_t x, uint16_t y, uint32_t rank);
void pmu_tick(PMU* p);
void pmu_apply_meta(PMU* p);
void pmu_apply_regs(PMU* p);
