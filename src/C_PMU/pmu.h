// pmu.h ------------------------------------------------------
#pragma once
#include "types.h"
#include "policy.h"
#include "fifo.h"
#include "policy_rr_firstfree.h"

typedef struct {
  // Ports (inboxes) and Outboxes (to deliver after commit)
  Fifo in_req_space[DIRS], in_rsp_space[DIRS], in_req_data[DIRS], in_data[DIRS], in_dealloc[DIRS], in_upd[DIRS], in_mem_read;
  Fifo out_req_space[DIRS], out_rsp_space[DIRS], out_req_data[DIRS], out_data[DIRS], out_dealloc[DIRS], out_upd[DIRS], out_mem_read;

  // Local data/token I/O
  Fifo data_in, token_in, data_out, token_out;

  // State
  uint32_t cycle;
  StopToken rank;
  Coords   coords;
  bool has_nb[DIRS];
  TokID token_counter;

  // Memory / metadata
  bool set_free[SETS];
  TaggedTile mem[SETS][FRPS];
  bool next_valid[SETS][FRPS];
  StorageAddr next_ptr[SETS][FRPS];
  StorageAddr first_entry[MAX_ENTRIES]; bool first_valid[MAX_ENTRIES];
  bool token_complete[MAX_ENTRIES];

  // Bookkeeping
  bool space_req_in_flight, seen_yes;
  int  rr_space, rr_dealloc, rr_store, rr_load, rr_reqdata, rr_upd;
  int  num_space_reqs, num_space_rsps;

  // Policies
  ArbitrationPolicy arb;
  SpacePolicy       space;

  // Scratch per cycle
  bool have_next_free; StorageAddr next_free;
  bool data_req_in_flight;
  bool loading_for_neighbor;

  // Metadata for pointers
  StorageAddr prev;
  bool load_in_progress;
  LoadState next_load_addr;
  LoadState next_load_for_neighbor;
} PMU;

// Effects/commit boundary ------------------------------------
typedef struct {
  // “effects” are just writes/enqueues into outboxes + local writes
  // (kept empty here; phases call fifo_enq on out_* and set state fields)
} Effects;

void pmu_init(PMU* p, Coords c, StopToken rank, ArbitrationPolicy a, SpacePolicy s);
void pmu_tick_compute(PMU* p); // run phases in order, enqueue to outboxes
void pmu_tick_commit (PMU* p, PMU* neighbors[DIRS]); // deliver outboxes atomically
