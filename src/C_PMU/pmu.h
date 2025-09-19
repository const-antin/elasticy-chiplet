#pragma once
#include "types.h"
#include "pmu_reg_fields.h"
#include <string.h>
#include <assert.h>
#include "fifo.h"
#include "policy.h"

#ifndef PMU_LOG_LEVEL
#define PMU_LOG_LEVEL 1
#endif
#define PMU_ASSERT(expr) do{ if(!(expr)) { assert(expr); } } while(0)
#define PMU_LOG(level,p,fmt,...) do{ if((level)<=PMU_LOG_LEVEL) \
  printf("[C%u,%u][%s][cyc=%u] " fmt "\n", (p)->coords.x,(p)->coords.y,__func__,(p)->cycle, ##__VA_ARGS__); }while(0)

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

// Optional: stage per-tick metadata link writes, applied in commit.
#ifndef PMU_MAX_META_WRITES
#define PMU_MAX_META_WRITES 32
#endif
typedef struct { StorageAddr prev, next; } LinkUpd;
typedef struct { LinkUpd buf[PMU_MAX_META_WRITES]; int n; } MetaWriteBuf;

typedef struct {
  // Ports (unchanged from your code)
  Fifo in_req_space[DIRS],  out_req_space[DIRS];
  Fifo in_rsp_space[DIRS],  out_rsp_space[DIRS];
  Fifo in_req_data[DIRS],   out_req_data[DIRS];
  Fifo in_data[DIRS],       out_data[DIRS];
  Fifo in_dealloc[DIRS],    out_dealloc[DIRS];
  Fifo in_upd[DIRS],        out_upd[DIRS];
  Fifo in_mem_read,         out_mem_read;
  Fifo data_in, data_out, token_in, token_out;
} PMUPorts;

typedef struct {
  // Persistent arrays (memories)
  bool        first_valid[MAX_ENTRIES]; // by construction no duplicate writes (vector)
  StorageAddr first_entry[MAX_ENTRIES]; // by construction no duplicate writes (vector)
  TaggedTile  mem[SETS][FRPS]; // write once guaranteed because either store from self or store from neighbor, not both
  bool        next_valid[SETS][FRPS]; // only set in stage_link, either only storing from self or storing from neighbor (return statement), or from update pointer (diff loc). Vector
  StorageAddr next_ptr  [SETS][FRPS]; // only set in stage_link, either only storing from self or storing from neighbor (return statement), or from update pointer (diff loc). Vector
  bool        set_free[SETS]; // only set at init, used in space
  bool        has_nb[DIRS]; // only set at init
} PMUMem;

typedef struct { // ephemeral scratch per tick (combinational temps)
  StorageAddr next_free;
  bool have_next_free;
  bool space_req_in_flight;
  int num_space_reqs;
  bool input_from_neighbor_used;
} PMUWires;

typedef struct {
    bool next_free;
    bool have_next_free;
    bool space_req_in_flight;
    bool num_space_reqs;
    bool input_from_neighbor_used;
} PMU_WiresValid;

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

  // Resources (once-per-cycle)
  MemReadPort mp;
  MetaWriteBuf upd;   // staged next_valid/next_ptr writes
} PMU;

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

// ---- Single mem-read token ----
static inline bool pmu_try_mem_read(PMU* p, MRKind k, StorageAddr loc, bool dealloc, StopToken st, int direction){
  if (p->mp.taken) return false;
  p->mp = (MemReadPort){ .taken=true, .kind=k, .loc=loc, .deallocate=dealloc, .st=st, .direction=direction };
  return true;
}

// Stage a metadata link write (applied in commit)
static inline void pmu_stage_link(PMU* p, StorageAddr prev, StorageAddr next){
  PMU_ASSERT(p->upd.n < PMU_MAX_META_WRITES);
  p->upd.buf[p->upd.n++] = (LinkUpd){prev,next};
}

// Convenience
static inline bool pmu_is_tail(PMU* p, StorageAddr a){
  return a.frame==FRPS-1 || !p->mems.next_valid[a.set][a.frame];
}
static inline Message msg_req_space(void){ return (Message){.tag=MSG_REQ_SPACE}; }
static inline Message msg_rsp_yes(StorageAddr l){ return (Message){.tag=MSG_RSP_SPACE_YES,.loc=l}; }
static inline Message msg_rsp_no(void){ return (Message){.tag=MSG_RSP_SPACE_NO}; }
static inline Message msg_dealloc(StorageAddr l){ return (Message){.tag=MSG_DEALLOC,.loc=l}; }
static inline Message msg_store(StorageAddr l, TaggedTile t){ return (Message){.tag=MSG_STORE,.dw={.data=t,.loc=l,.has_next=false}}; }
static inline Message msg_load_req(StorageAddr l, bool dealloc){ return (Message){.tag=MSG_REQ_LOAD,.req={.loc=l,.deallocate=dealloc}}; }
static inline Message msg_upd_next(StorageAddr prev, StorageAddr next){ return (Message){.tag=MSG_UPD_NEXT,.upd={.prev=prev,.next=next}}; }
static inline Message msg_token(uint32_t id, bool deallocate, StopToken st){ return (Message){.tag=MSG_TOKEN,.tk={.id=id,.deallocate=deallocate,.st=st}}; }
static inline Message msg_mem_read(MRKind kind, StorageAddr l, bool deallocate, StopToken st, int direction){ return (Message){.tag=MSG_MEM_READ, .mem_read = {.kind = kind, .loc = l, .deallocate = deallocate, .st = st, .direction = direction}}; }
static inline Message msg_data(Tile t, StopToken st){ return (Message){.tag=MSG_DATA,.data={.t=t,.st=st}}; }
static inline Message msg_load(DataWithNext dw){ return (Message){.tag=MSG_LOAD,.dw=dw}; }
static inline Message msg_end(void){ return (Message){.tag=MSG_END}; }

void pmu_init(PMU *p, Coords c, StopToken rank, ArbitrationPolicy a, SpacePolicy s);
void pmu_begin_tick(PMU *p);
void pmu_tick_compute(PMU *p);               // your phases (read cur+FIFOs; write via PMU_SET / enqueue; use pmu_try_mem_read)
void pmu_tick_commit(PMU *p, PMU *nb[DIRS]); // pump, apply staged writes, emit mem_read, apply reg writes

typedef struct Grid {
  PMU g[NUM_PMUS][NUM_PMUS];  // index as g[x][y] to match pmus[x][y]
} Grid;
