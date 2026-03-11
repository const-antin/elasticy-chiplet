#pragma once
#include "types.h"
#include "pmu_reg_fields.h"
#include <string.h>
#include <stdint.h>
#include <assert.h>
#include "fifo.h"
#include "policy.h"
#include <stdlib.h>
#include "bounds.h"
#include "token_counter.h"

#define PMU_ASSERT(expr) do{ if(!(expr)) { assert(expr); } } while(0)

typedef struct { // true registers (persistent)
  #define X(T,F) T F;
  PMU_REG_FIELDS(X)
  #undef X
} PMURegs;

typedef struct { // proposed values this tick
  #define X(T,F) T F;
  PMU_REG_FIELDS(X)
  #undef X
} PMUNext;

typedef struct { // which regs are being written this tick
  #define X(T,F) bool F##_set;
  PMU_REG_FIELDS(X)
  #undef X
} PMUMask;

// ------------------------------------------------------------
// Internal token queues (NOT using fifo.h because fifo.h stores Message
// and FIFO_CAP is global; we want small fixed-cap token buffers).
// We still enforce "one enqueue per cycle" using fifo_epoch to match
// your FIFO multiwrite discipline.
// ------------------------------------------------------------
#ifndef TOK_RESERVE_CAP
#define TOK_RESERVE_CAP 4
#endif
#ifndef TOK_DEALLOC_CAP
#define TOK_DEALLOC_CAP 8
#endif

typedef struct {
  TokID buf[TOK_RESERVE_CAP];
  int h, t, n;
  uint32_t last_enq_epoch;
} TokReserveQ;

typedef struct {
  TokID buf[TOK_DEALLOC_CAP];
  int h, t, n;
  uint32_t last_enq_epoch;
  bool deallocate; 
} TokDeallocQ;

static inline void tokres_init(TokReserveQ* q) {
  q->h=q->t=q->n=0;
  q->last_enq_epoch = UINT32_MAX;
}
static inline bool tokres_empty(const TokReserveQ* q){ return q->n==0; }
static inline bool tokres_full (const TokReserveQ* q){ return q->n==TOK_RESERVE_CAP; }
static inline void tokres_enq(TokReserveQ* q, TokID id){
  PMU_ASSERT(!tokres_full(q));
  PMU_ASSERT(q->last_enq_epoch != fifo_epoch && "double enqueue to tok reserve in same cycle");
  q->last_enq_epoch = fifo_epoch;
  q->buf[q->t] = id;
  q->t = (q->t+1) % TOK_RESERVE_CAP;
  q->n++;
}
static inline TokID tokres_deq(TokReserveQ* q){
  PMU_ASSERT(!tokres_empty(q));
  TokID id = q->buf[q->h];
  q->h = (q->h+1) % TOK_RESERVE_CAP;
  q->n--;
  return id;
}

static inline void tokd_init(TokDeallocQ* q) {
  q->h=q->t=q->n=0;
  q->last_enq_epoch = UINT32_MAX;
}
static inline bool tokd_empty(const TokDeallocQ* q){ return q->n==0; }
static inline bool tokd_full (const TokDeallocQ* q){ return q->n==TOK_DEALLOC_CAP; }
static inline void tokd_enq(TokDeallocQ* q, TokID id){
  PMU_ASSERT(!tokd_full(q));
  q->buf[q->t] = id;
  q->t = (q->t+1) % TOK_DEALLOC_CAP;
  q->n++;
}

static inline TokID tokd_deq(TokDeallocQ* q){
    PMU_ASSERT(!tokd_empty(q));
    TokID id = q->buf[q->h];
    q->h = (q->h+1) % TOK_DEALLOC_CAP;
    q->n--;
    return id;
}


// Optional: stage per-tick metadata link writes, applied in commit.
#ifndef PMU_MAX_META_WRITES
#define PMU_MAX_META_WRITES 64
#endif
typedef struct { StorageAddr prev, next; } LinkUpd;
typedef struct { LinkUpd buf[PMU_MAX_META_WRITES]; int n; } MetaWriteBuf;

typedef struct {
  // Ports (unchanged from your code)
  Fifo in_req_space[DIRS],  out_req_space[DIRS];
  Fifo in_rsp_space[DIRS],  out_rsp_space[DIRS];
  Fifo in_req_data[DIRS],   out_req_data[DIRS];
  Fifo noc_data_in;
  Fifo noc_data_out;
  Fifo in_dealloc[DIRS],    out_dealloc[DIRS];
  Fifo in_upd[DIRS],        out_upd[DIRS];
  Fifo in_mem_read_self,    out_mem_read_self;
  Fifo in_mem_read_nb,      out_mem_read_nb;
  Fifo data_in, data_out, token_in, token_out;
} PMUPorts;

typedef struct {
  // Persistent arrays (memories)
  bool        first_valid[MAX_ENTRIES]; // by construction no duplicate writes (vector)
  StorageAddr first_entry[MAX_ENTRIES]; // by construction no duplicate writes (vector)
  TaggedTile  mem[SETS][FRPS]; // write once guaranteed because either store from self or store from neighbor, not both
  bool        next_valid[SETS][FRPS]; // only set in stage_link, either only storing from self or storing from neighbor (return statement), or from update pointer (diff loc). Vector
  StorageAddr next_ptr  [SETS]; // only set in stage_link, either only storing from self or storing from neighbor (return statement), or from update pointer (diff loc). Vector
  int8_t      early_exit_frame[SETS]; // -1 = normal (full FRPS frames); >=0 = chain exits via next_ptr after this frame (migration partial set)
  bool        set_free[SETS]; // only set at init, used in space
  bool        set_used[SETS]; // true once we've stored to this set; cleared on free; used to free unused sets on reconfigure
  bool        has_nb[DIRS]; // only set at init
} PMUMem;

#define PMU_WIRE_FIELDS(X) \
    X(StorageAddr, next_free) \
    X(bool,        have_next_free) \
    X(bool,        space_req_in_flight) \
    X(int,         num_space_reqs) \
    X(bool,        data_req_in_flight) \
    X(int,         off_chip_latency_counter) \
    X(bool,        off_chip_in_progress) \
    X(bool,        self_load_active) \
    X(TokID,       self_load_token) 

typedef struct {
    #define X(T,F) T F;
    PMU_WIRE_FIELDS(X)
    #undef X
} PMUWires;

typedef struct {
    #define X(T,F) bool F;
    PMU_WIRE_FIELDS(X)
    #undef X
} PMU_WiresValid;

#define NUM_OFF_CHIP_PIPELINED FRPS
typedef struct {
    TaggedTile out[NUM_OFF_CHIP_PIPELINED];
    bool next_valid[NUM_OFF_CHIP_PIPELINED];
    StorageAddr next_ptr[NUM_OFF_CHIP_PIPELINED];
} PipelineReadResult;

typedef struct {
    DataWithNext frames[FRPS];
    int count;
    int drain_idx;
    bool complete;
} NeighborLoadBuffer;

#define OFFCHIP_LATENCY 1
#define BUFFER_SIZE 8192

typedef struct {
    TaggedTile data[BUFFER_SIZE]; // Can be bigger, just a fixed size for compilation
    bool        next_valid[BUFFER_SIZE]; 
    StorageAddr next_ptr  [BUFFER_SIZE];
    int next_unread;
    int next_free;
    int count; // number of elements in the buffer
} OffChipBuffer;

typedef struct {
    uint32_t ctr_stores_onchip;
    uint32_t ctr_stores_offchip;
    uint32_t ctr_stores_neighbor;
    uint32_t ctr_stores_for_neighbor;
    uint32_t ctr_loads_onchip;
    uint32_t ctr_loads_offchip;
    uint32_t ctr_loads_neighbor;
    uint32_t ctr_loads_served_neighbor;
    uint32_t ctr_tokens_emitted;
    uint32_t ctr_sets_freed;
    uint32_t ctr_total_cycles;
    uint32_t ctr_busy_cycles;
    uint32_t ctr_offchip_reads;
    uint32_t ctr_offchip_tiles_read;
    uint32_t ctr_offchip_tiles_written;
} PMUStats;

typedef struct {
  // IDs / policies
  Coords        coords;
  StopToken     rank;
  ArbitrationPolicy arb;
  SpacePolicy   space; // Justify this: did this in Bluespec, but also frees happen before allocs -> frees cannot have conflict (vector), and if allocating freed set, then wire could handle this

  // Clock & state
  uint32_t cycle;
  PMURegs  cur;
  PMUNext  next;
  PMUMask  set;
  PMUPorts ports;
  PMUMem   mems;
  PMUWires wires;
  PMU_WiresValid wires_valid;

  // Token counter (free-list managed, single write per cycle)
  TokenCounter tc;

  // ---- Token lifecycle helpers ----
  TokReserveQ reserve_q;   // reserved token IDs for STORE stream-building
  TokDeallocQ dealloc_q;   // dealloc requests, enqueued at final data_out beat

  // ---- Store stream builder state ----
  StorageAddr sb_first;
  bool store_tok_valid;
  TokID store_tok;
  Coords   store_origin;
  uint32_t store_origin_offset;

  // Per-PMU token offset for global uniqueness
  uint32_t token_offset;

  // Resources (once-per-cycle)
  MemReadPort mp;
  MetaWriteBuf upd;   // staged next_valid/next_ptr writes

  PipelineReadResult offchip_read_result;
  OffChipBuffer buf;
  NeighborLoadBuffer nb_load_buf;

  // Pending dealloc walk queue: when a load completes and dealloc_walk_active
  // is already set (or was already written this tick), we queue the new walk here.
  #define PENDING_DEALLOC_CAP 16
  StorageAddr pending_dealloc_walks[16];
  int pending_dealloc_head;
  int pending_dealloc_tail;
  int pending_dealloc_count;

  bool init_cycle;

  // Shadow FIFO: tracks pipeline addresses in sync with BSV consumption.
  // Push when a tile enters the load pipeline; pop when BSV dequeues from
  // data_out.  At pause, HEAD = exact resume address.
  #define RESUME_FIFO_CAP 16
  struct {
      StorageAddr addr[RESUME_FIFO_CAP];
      uint32_t    orig_token[RESUME_FIFO_CAP];
      int h, t, n;
  } resume_fifo;

  // Deferred deallocation: load-path deallocs are queued here and only
  // processed once the shadow FIFO is fully drained (all tiles consumed by
  // BSV).  This prevents sets from being freed while shadow FIFO entries
  // still reference them.
  #define DEFERRED_DEALLOC_CAP 8
  struct {
      uint32_t token[DEFERRED_DEALLOC_CAP];
      int h, t, n;
  } deferred_dealloc;

  // Epoch counter: incremented on each pause. Carried in MSG_REQ_LOAD and
  // echoed in MSG_LOAD responses so the receiver can discard stale responses
  // from a previous configuration's in-flight request.
  uint8_t load_epoch;

  // Epoch at which the current off-chip load was initiated.
  // Compared against load_epoch when the result is ready; if lower, the
  // result is discarded (the PMU was reconfigured while the load was in flight).
  uint8_t off_chip_load_epoch;

  // When true, we're discarding neighbor load data post-pause until has_next=false or buffer full
  bool paused_discard_neighbor;

  // Set when the current token_counter has been emitted; prevents re-storing
  // into an already-completed stream while the token stays allocated for loads.
  bool current_token_emitted;

  // ---- Per-PMU load state (was global static) ----
  struct {
      void     *cursor;      // HeapNode*
      TokID     token;
      bool      deallocate;
      StopToken st;
      bool      active;
  } sload;

  // Performance counters
  PMUStats stats;
  bool busy_this_cycle;
} PMU;

// ---- Resume FIFO helpers ----
static inline void resume_fifo_init(PMU* p) {
    p->resume_fifo.h = p->resume_fifo.t = p->resume_fifo.n = 0;
}
static inline void resume_fifo_push(PMU* p, StorageAddr a, uint32_t tok) {
    if (p->resume_fifo.n >= RESUME_FIFO_CAP) {
        // Overrun: pop oldest to make room (BSV is behind — should not
        // normally happen with pipeline depth <= 3).
        p->resume_fifo.h = (p->resume_fifo.h + 1) % RESUME_FIFO_CAP;
        p->resume_fifo.n--;
    }
    int t = p->resume_fifo.t;
    p->resume_fifo.addr[t] = a;
    p->resume_fifo.orig_token[t] = tok;
    p->resume_fifo.t = (t + 1) % RESUME_FIFO_CAP;
    p->resume_fifo.n++;
}
static inline void resume_fifo_pop(PMU* p) {
    if (p->resume_fifo.n > 0) {
        p->resume_fifo.h = (p->resume_fifo.h + 1) % RESUME_FIFO_CAP;
        p->resume_fifo.n--;
    }
}

// ---- Deferred dealloc FIFO helpers ----
static inline void deferred_dealloc_init(PMU* p) {
    p->deferred_dealloc.h = p->deferred_dealloc.t = p->deferred_dealloc.n = 0;
}
static inline void deferred_dealloc_push(PMU* p, uint32_t global_tok) {
    if (p->deferred_dealloc.n >= DEFERRED_DEALLOC_CAP) {
        fprintf(stderr, "deferred_dealloc overflow at PMU(%d,%d)\n", p->coords.x, p->coords.y);
        return;
    }
    int t = p->deferred_dealloc.t;
    p->deferred_dealloc.token[t] = global_tok;
    p->deferred_dealloc.t = (t + 1) % DEFERRED_DEALLOC_CAP;
    p->deferred_dealloc.n++;
}

void deferred_dealloc_flush(PMU* p);

// ---- Write-once to regs ----
#define PMU_SET(p, field, value) do{                   \
  PMU_ASSERT(!(p)->set.field##_set && "double write"); \
  (p)->next.field = (value);                           \
  (p)->set.field##_set = true;                         \
} while(0)

#define WIRE_SET(p, field, value) do{                   \
  (p)->wires.field = (value);                           \
  (p)->wires_valid.field = true;                        \
} while(0)

#define PMU_GET(p, field) ((p)->cur.field)

#define NOW_FLAG(p, fld)   ((p)->wires_valid.fld ? (p)->wires.fld : PMU_GET(p, fld))
#define NOW_VAL(p, fld)    ((p)->wires_valid.fld ? (p)->wires.fld : PMU_GET(p, fld))

// ---- Dealloc walk request queue (applied by ph_dealloc_walk) ----
static inline void pmu_enqueue_dealloc_walk(PMU* p, StorageAddr addr) {
    PMU_ASSERT(p->pending_dealloc_count < 16 && "pending dealloc walk queue overflow");
    p->pending_dealloc_walks[p->pending_dealloc_tail] = addr;
    p->pending_dealloc_tail = (p->pending_dealloc_tail + 1) % 16;
    p->pending_dealloc_count++;
}

static inline bool pmu_pop_dealloc_walk(PMU* p, StorageAddr* out_addr) {
    if (p->pending_dealloc_count == 0) return false;
    *out_addr = p->pending_dealloc_walks[p->pending_dealloc_head];
    p->pending_dealloc_head = (p->pending_dealloc_head + 1) % 16;
    p->pending_dealloc_count--;
    return true;
}

// ---- Single mem-read token ----
static inline bool pmu_try_mem_read(PMU* p, MRKind k, StorageAddr loc, bool dealloc, StopToken st, Coords requestor){
  if (p->mp.taken) return false;
  p->mp = (MemReadPort){ .taken=true, .kind=k, .loc=loc, .deallocate=dealloc, .st=st, .requestor=requestor };
  return true;
}

// ---- Bounds helpers (fail-fast) ----
static inline void pmu_check_dir(int dir, const char* what) {
  PMU_BOUNDS_CHECK_I(dir, DIRS, what);
}

static inline void pmu_check_token_id(TokID id, const char* what) {
  // TokID is uint32_t; only upper bound matters.
  PMU_BOUNDS_CHECK_U(id, (TokID)MAX_ENTRIES, what);
}

static inline StorageAddr pmu_bogus_prev(void) {
    Coords c = { 0, 0 };
    StorageAddr a = { -2, 0, c };
    return a;
}

static inline bool pmu_is_offchip_addr(StorageAddr a) {
  return a.set == -1;
}

static inline bool pmu_is_sentinel_addr(StorageAddr a) {
  return a.set == -3;
}

static inline uint32_t pmu_idx_from_coords(Coords c) {
    return (uint32_t)(c.y * NUM_PMUS + c.x);
}
static inline Coords coords_from_pmu_idx(uint32_t idx) {
    return (Coords){ .x = (int)(idx % NUM_PMUS), .y = (int)(idx / NUM_PMUS) };
}
static inline bool is_local_token(PMU* p, uint32_t global_tok) {
    return (global_tok / MAX_ENTRIES) == pmu_idx_from_coords(p->coords);
}
static inline TokID global_to_local_tok(uint32_t global_tok) {
    return (TokID)(global_tok % MAX_ENTRIES);
}
static inline Coords origin_coords_from_global_tok(uint32_t global_tok) {
    return coords_from_pmu_idx(global_tok / MAX_ENTRIES);
}

static inline void pmu_check_onchip_addr(PMU* p, StorageAddr a, const char* what) {
  (void)p;
  PMU_BOUNDS_CHECK(a.set >= 0 && a.set < SETS,
                  "%s: set out of bounds: set=%d (valid 0..%d) coords=(%d,%d) frame=%d",
                  what, (int)a.set, (int)(SETS - 1), a.coords.x, a.coords.y, (int)a.frame);
  PMU_BOUNDS_CHECK(a.frame >= 0 && a.frame < FRPS,
                  "%s: frame out of bounds: frame=%d (valid 0..%d) coords=(%d,%d) set=%d",
                  what, (int)a.frame, (int)(FRPS - 1), a.coords.x, a.coords.y, (int)a.set);
}

// Stage a metadata link write (applied in commit)
static inline void pmu_stage_link(PMU* p, StorageAddr prev, StorageAddr next){
  PMU_ASSERT(p->upd.n < PMU_MAX_META_WRITES);
  p->upd.buf[p->upd.n++] = (LinkUpd){prev,next};
}

// Chain helpers (on-chip: next_ptr/next_valid). Use only when loc is on-chip.
static inline StorageAddr next_addr_in_chain(PMU* p, StorageAddr loc) {
  if (loc.frame == FRPS - 1 || p->mems.early_exit_frame[loc.set] == loc.frame)
    return p->mems.next_ptr[loc.set];
  return (StorageAddr){ .coords = loc.coords, .set = loc.set, .frame = (int16_t)(loc.frame + 1) };
}
static inline bool is_chain_tail(PMU* p, StorageAddr loc) {
  return !p->mems.next_valid[loc.set][loc.frame];
}


static inline Message msg_req_space(Coords origin) {
    return (Message){.tag=MSG_REQ_SPACE, .origin=origin, .current_depth=1};
}
static inline Message msg_rsp_yes(Coords origin, StorageAddr l) {
    return (Message){.tag=MSG_RSP_SPACE_YES, .origin=origin, .loc=l};
}
static inline Message msg_rsp_no(Coords origin) {
    return (Message){.tag=MSG_RSP_SPACE_NO, .origin=origin};
}
static inline Message msg_dealloc(Coords origin, StorageAddr l, Coords target) {
    return (Message){.tag=MSG_DEALLOC, .origin=origin, .loc=l, .target=target};
}
static inline Message msg_store(Coords origin, StorageAddr l, TaggedTile t, Coords target) {
    return (Message){.tag=MSG_STORE, .origin=origin, .dw={.data=t, .loc=l, .has_next=false}, .target=target};
}
static inline Message msg_load_req(Coords origin, StorageAddr l, bool dealloc, Coords target, TokID token, uint8_t epoch) {
    Message m = {.tag=MSG_REQ_LOAD, .origin=origin, .req={.loc=l, .deallocate=dealloc, .token=token}, .target=target};
    m.load_epoch = epoch;
    return m;
}
static inline Message msg_upd_next(Coords origin, StorageAddr prev, StorageAddr next, Coords target) {
    return (Message){.tag=MSG_UPD_NEXT, .origin=origin, .upd={.prev=prev, .next=next}, .target=target};
}
static inline Message msg_token(Coords origin, uint32_t id, bool deallocate, StopToken st) {
    return (Message){.tag=MSG_TOKEN, .origin=origin, .tk={.id=id, .deallocate=deallocate, .st=st}};
}
static inline Message msg_mem_read(Coords origin, MRKind kind, StorageAddr l, bool deallocate, StopToken st, Coords requestor, TokID token, uint8_t epoch) {
    Message m = {.tag=MSG_MEM_READ, .origin=origin, .mem_read={.kind=kind, .loc=l, .deallocate=deallocate, .st=st, .requestor=requestor, .token=token}};
    m.load_epoch = epoch;
    return m;
}
static inline Message msg_data(Coords origin, Tile t, StopToken st) {
    return (Message){.tag=MSG_DATA, .origin=origin, .data={.t=t, .st=st}};
}
static inline Message msg_load(Coords origin, DataWithNext dw, Coords target, uint8_t epoch) {
    Message m = {.tag=MSG_LOAD, .origin=origin, .dw=dw, .target=target};
    m.load_epoch = epoch;
    return m;
}
static inline Message msg_end() {
    return (Message){.tag=MSG_END};
}
static inline Message msg_dealloc_token(Coords origin, Coords target, TokID local_tok) {
    Message m = {0};
    m.tag    = MSG_DEALLOC_TOKEN;
    m.origin = origin;
    m.target = target;
    m.tk.id  = local_tok;
    return m;
}

static inline Message msg_dealloc_walk_req(Coords origin, StorageAddr loc, Coords target) {
    Message m = {0};
    m.tag    = MSG_DEALLOC_WALK_REQ;
    m.origin = origin;
    m.target = target;
    m.loc    = loc;
    return m;
}

static inline Message msg_dealloc_walk_ret(Coords origin, StorageAddr loc, Coords target, bool has_next) {
    Message m = {0};
    m.tag    = MSG_DEALLOC_WALK_RET;
    m.origin = origin;
    m.target = target;
    m.loc    = loc;  // set = (uint16_t)-1 means “done”
    m.has_next = has_next;
    return m;
}

void pmu_init(PMU *p, Coords c, StopToken rank, ArbitrationPolicy a, SpacePolicy s);
void pmu_begin_tick(PMU *p);
void pmu_tick_compute(PMU *p);               // your phases (read cur+FIFOs; write via PMU_SET / enqueue; use pmu_try_mem_read)
typedef struct {
    Fifo req_space;
    Fifo rsp_space;
    Fifo req_data;
    Fifo dealloc;
    Fifo upd;
} TransitLink;

typedef struct Grid {
  PMU g[NUM_PMUS][NUM_PMUS];
  TransitLink transit[NUM_PMUS][NUM_PMUS][DIRS];
} Grid;

void pmu_tick_commit(PMU *p, TransitLink transit_out[DIRS]);
void pmu_display_stats(PMU *p);

// Returns N, S, W, E, or DIR_NONE if not adjacent
static inline int routing_direction(const Coords* from, const Coords* to) {
    if (to->x < from->x) return W;
    if (to->x > from->x) return E;
    if (to->y < from->y) return N;
    if (to->y > from->y) return S;
    return DIR_NONE; // Already at destination
}

static inline bool can_forward_message(PMU* p, Fifo* src_fifo, Fifo* outboxes) {
    Message m;
    if (fifo_peek(src_fifo, &m)) {
      // printf("Peeked message from %d, %d\n", m.origin.x, m.origin.y);
        if (!coords_eq(&m.target, &p->coords)) {
            // printf("Cannot forward message to %d, %d because target is not the same as the current coordinates\n", m.target.x, m.target.y);
            int dir = routing_direction(&p->coords, &m.target);
            pmu_check_dir(dir, "routing_direction(outboxes)");
            if (fifo_full(&outboxes[dir])) {
                PMU_PRINTF(PMU_PREFIX "Cannot forward: outbox[%d] full\n", PMU_COORDS(p), dir);
                return false;
            }
        }
    }
    // printf("Can forward message to %d, %d\n", m.target.x, m.target.y);
    return true;
}
