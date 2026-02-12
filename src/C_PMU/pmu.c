// pmu_simple.c  — heap-backed PMU for testing.
// Same headers, same external API, same stream semantics.
// No hardware realism: no scratchpad banking, no neighbor space
// negotiation, no off-chip buffers, no dealloc walks.
// Every incoming tile is malloc'd into a singly-linked list per token.
//
// Compiles against the SAME pmu.h / types.h / fifo.h / policy.h / etc.
// ---------------------------------------------------------------
#include "pmu.h"
#include <string.h>
#include <stdlib.h>
#include "off_chip.h"

uint32_t fifo_epoch = 0;

// ---- Heap-backed linked-list node for tile storage ----
typedef struct HeapNode {
    TaggedTile      tile;
    struct HeapNode *next;   // NULL == tail
} HeapNode;

// Per-token stream bookkeeping (replaces first_entry / scratchpad / next_ptr)
typedef struct {
    HeapNode *head;   // first node in the stream
    HeapNode *tail;   // last node (for O(1) append)
    bool      valid;  // token is in use
} StreamInfo;

// NOTE: streams are now per-PMU (in the PMU struct), not global.

// ---- helpers ----
typedef struct { StopToken new_st; bool emit; } StopEval;
static inline StopEval processStopToken(StopToken st, StopToken rank) {
    if (st.st >= rank.st) return (StopEval){ (StopToken){ st.st - rank.st }, true };
    return (StopEval){ (StopToken){ st.st }, false };
}

// ---- Free all nodes in a stream (works with per-PMU stream entries) ----
static void stream_free_pmu(PMU *p, int idx) {
    HeapNode *cur = (HeapNode *)p->streams[idx].head;
    while (cur) {
        HeapNode *tmp = cur;
        cur = cur->next;
        free(tmp);
    }
    p->streams[idx].head = p->streams[idx].tail = NULL;
    p->streams[idx].valid = false;
}

// ---- Append a tile to a per-PMU stream ----
static void stream_append_pmu(PMU *p, int idx, TaggedTile tt) {
    HeapNode *n = (HeapNode *)malloc(sizeof(HeapNode));
    PMU_ASSERT(n && "malloc failed in stream_append_pmu");
    n->tile = tt;
    n->next = NULL;
    if (!p->streams[idx].tail) {
        p->streams[idx].head = p->streams[idx].tail = n;
    } else {
        ((HeapNode *)p->streams[idx].tail)->next = n;
        p->streams[idx].tail = n;
    }
}

// ================================================================
// Simple load state — tracks an ongoing read-out of a stream
// ================================================================
typedef struct {
    HeapNode *cursor;
    TokID     token;
    bool      deallocate;
    StopToken st;
    bool      active;
} SimpleLoadState;

// NOTE: sload is now per-PMU (in the PMU struct), not global.
// Access via p->sload in all functions.

// ================================================================
// Public API — same signatures as pmu.c
// ================================================================

void pmu_init(PMU *p, Coords c, StopToken rank, ArbitrationPolicy a, SpacePolicy s) {
    memset(p, 0, sizeof(*p));
    p->coords = c;
    p->rank   = rank;
    p->arb    = a;
    p->space  = s;

    // Init all FIFOs (neighbor ports exist but stay empty in this impl)
    for (int d = 0; d < DIRS; ++d) {
        fifo_init(&p->ports.in_req_space[d]);  fifo_init(&p->ports.out_req_space[d]);
        fifo_init(&p->ports.in_rsp_space[d]);  fifo_init(&p->ports.out_rsp_space[d]);
        fifo_init(&p->ports.in_req_data[d]);   fifo_init(&p->ports.out_req_data[d]);
        fifo_init(&p->ports.in_dealloc[d]);    fifo_init(&p->ports.out_dealloc[d]);
        fifo_init(&p->ports.in_upd[d]);        fifo_init(&p->ports.out_upd[d]);
    }
    fifo_init(&p->ports.noc_data_in);  fifo_init(&p->ports.noc_data_out);
    fifo_init(&p->ports.in_mem_read);  fifo_init(&p->ports.out_mem_read);
    fifo_init(&p->ports.data_in);      fifo_init(&p->ports.data_out);
    fifo_init(&p->ports.token_in);     fifo_init(&p->ports.token_out);

    // Off-chip / buffer stubs — zero them so nothing blows up if someone
    // inspects the struct, but we never use them.
    offchip_buffer_init(p);
    PMU_SET(p, off_chip_ready, false);
    PMU_SET(p, off_chip_in_progress, false);
    PMU_SET(p, dealloc_walk_active, false);
    PMU_SET(p, next_free_token, 1);
    token_counter_init(&p->tc);

    uint32_t new_tok;
    if (token_counter_allocate(&p->tc, &new_tok)) {
        printf(PMU_PREFIX "Allocated initial token %d\n", PMU_COORDS(p), new_tok);
        PMU_SET(p, token_counter, (uint32_t)new_tok);
    }

    // Clear per-PMU heap stream table
    for (uint32_t i = 0; i < MAX_ENTRIES; ++i) {
        p->streams[i].head = p->streams[i].tail = NULL;
        p->streams[i].valid = false;
    }

    // Mark sets free (unused but keeps policy happy)
    for (int sidx = 0; sidx < SETS; ++sidx) p->mems.set_free[sidx] = true;
    p->cur.prev = (StorageAddr){0, 0, p->coords};

    // Reset per-PMU load state
    memset(&p->sload, 0, sizeof(p->sload));
}

void pmu_begin_tick(PMU *p) {
    memset(&p->next, 0, sizeof(p->next));
    memset(&p->set,  0, sizeof(p->set));
    memset(&p->wires,       0, sizeof(p->wires));
    memset(&p->wires_valid, 0, sizeof(p->wires_valid));
    p->mp  = (MemReadPort){0};
    p->upd.n = 0;
}

// ---- Store phase: consume data_in, heap-allocate, track stream ----
static void simple_store(PMU *p) {
    Message m;
    if (!fifo_peek(&p->ports.data_in, &m)) return;
    if (m.tag != MSG_DATA) return;

    StopEval se = processStopToken(m.data.st, p->rank);

    // Back-pressure: if this element completes a stream we need token_out room.
    if (se.emit && fifo_full(&p->ports.token_out)) {
        printf(PMU_PREFIX "OUTPUT FULL, NOT STORING\n", PMU_COORDS(p));
        return;
    }

    TokID tok = (TokID)PMU_GET(p, token_counter);

    // Back-pressure: current token was already emitted and no new token is
    // available.  Do NOT dequeue — leave data_in intact until a token frees up.
    if (p->current_token_emitted) {
        uint32_t new_tok;
        if (token_counter_allocate(&p->tc, &new_tok)) {
            printf(PMU_PREFIX "Late-allocated new token %d\n", PMU_COORDS(p), new_tok);
            PMU_SET(p, token_counter, (uint32_t)new_tok);
            tok = (TokID)new_tok;
            p->current_token_emitted = false;
            p->streams[tok].valid = false;
            p->streams[tok].head = p->streams[tok].tail = NULL;
        } else {
            printf(PMU_PREFIX "Cannot store: no free token IDs, back-pressuring\n", PMU_COORDS(p));
            return;
        }
    }

    // Consume
    fifo_deq(&p->ports.data_in, &m);
    se = processStopToken(m.data.st, p->rank);
    m.data.st = se.new_st;

    // First store in a new stream — mark stream valid
    if (!p->streams[tok].valid) {
        p->streams[tok].valid = true;
        p->streams[tok].head = p->streams[tok].tail = NULL;
    }

    // Heap-allocate and append
    TaggedTile tt = { .t = m.data.t, .st = m.data.st };
    stream_append_pmu(p, tok, tt);
    printf(PMU_PREFIX "STORED tile on heap for token %d (st=%d)\n",
           PMU_COORDS(p), tok, m.data.st.st);

    // If this element completes a stream, emit the token and allocate next.
    if (se.emit) {
        printf(PMU_PREFIX "Emitting token %d\n", PMU_COORDS(p), tok);
        fflush(stdout);
        fifo_enq(&p->ports.token_out,
                 msg_token(p->coords, tok, true, se.new_st));

        // Mark current token as emitted so we don't re-store into it.
        // Do NOT deallocate — the load side still needs it allocated.
        p->current_token_emitted = true;

        uint32_t new_tok;
        if (token_counter_allocate(&p->tc, &new_tok)) {
            printf(PMU_PREFIX "Allocated new token %d\n", PMU_COORDS(p), new_tok);
            PMU_SET(p, token_counter, (uint32_t)new_tok);
            p->current_token_emitted = false;
            p->streams[new_tok].valid = false;
            p->streams[new_tok].head = p->streams[new_tok].tail = NULL;
        } else {
            printf(PMU_PREFIX "No free token IDs available, will back-pressure next store\n", PMU_COORDS(p));
        }
    }
}

// ---- Load phase: consume token_in, walk heap list, emit to data_out ----
static void simple_load(PMU *p) {
    // Continue an in-progress load
    if (p->sload.active) {
        HeapNode *cursor = (HeapNode *)p->sload.cursor;
        if (!cursor) {
            // Stream exhausted — finalize
            p->sload.active = false;
            PMU_SET(p, load_in_progress, false);
            if (p->sload.deallocate) {
                printf(PMU_PREFIX "Load complete, deallocating token %d\n",
                       PMU_COORDS(p), p->sload.token);
                (void)token_counter_deallocate(&p->tc, p->sload.token);
                stream_free_pmu(p, p->sload.token);
            }
            return;
        }
        if (fifo_full(&p->ports.data_out)) return;

        TaggedTile tt = cursor->tile;

        // If this is the last node, stamp the output stop token
        if (!cursor->next) {
            int out_rank = p->rank.st + p->sload.st.st;
            tt.st = (StopToken){ out_rank };
        }

        printf(PMU_PREFIX "LOADING tile from heap for token %d, tile[0]=%04x\n",
               PMU_COORDS(p), p->sload.token, tt.t.word[0]);
        fifo_enq(&p->ports.data_out, msg_data(p->coords, tt.t, tt.st));
        p->sload.cursor = cursor->next;
        return;
    }

    // Start a new load from token_in
    if (PMU_GET(p, load_in_progress)) return;

    Message tk;
    if (!fifo_peek(&p->ports.token_in, &tk)) return;
    if (tk.tag != MSG_TOKEN) return;

    TokID id = tk.tk.id;
    if (token_counter_is_free(&p->tc, id) || !p->streams[id].valid) {
        printf(PMU_PREFIX "Not loading token %d: free=%d valid=%d\n",
               PMU_COORDS(p), id,
               token_counter_is_free(&p->tc, id), p->streams[id].valid);
        return;
    }

    fifo_deq(&p->ports.token_in, &tk);
    printf(PMU_PREFIX "Processing token %d with stop token %d\n",
           PMU_COORDS(p), id, (uint32_t)tk.tk.st.st);

    PMU_SET(p, load_in_progress, true);
    PMU_SET(p, input_token_st, tk.tk.st);

    p->sload.active     = true;
    p->sload.cursor     = p->streams[id].head;
    p->sload.token      = id;
    p->sload.deallocate = tk.tk.deallocate;
    p->sload.st         = tk.tk.st;
}

// ---- END token forwarding (identical semantics) ----
static void simple_handle_end_data_in(PMU *p) {
    Message m;
    if (fifo_empty(&p->ports.token_out) &&
        fifo_take_tag(&p->ports.data_in, MSG_END, &m)) {
        fifo_enq(&p->ports.token_out, msg_end());
    }
}

static void simple_handle_end_token_in(PMU *p) {
    if (!PMU_GET(p, load_in_progress) && !p->sload.active) {
        Message m;
        if (fifo_empty(&p->ports.data_out) &&
            fifo_take_tag(&p->ports.token_in, MSG_END, &m)) {
            printf(PMU_PREFIX "Received END on token_in\n", PMU_COORDS(p));
            fflush(stdout);
            fifo_enq(&p->ports.data_out, msg_end());
        }
    }
}

// ================================================================
// Tick compute
// ================================================================
void pmu_tick_compute(PMU *p) {
    pmu_begin_tick(p);
    token_counter_begin_tick(&p->tc);

    simple_handle_end_data_in(p);
    simple_handle_end_token_in(p);
    simple_load(p);
    simple_store(p);
}

// ================================================================
// Tick commit
// ================================================================
static inline void pump(PMU *p, Fifo *src, Fifo *dst, const char *name) {
    Message m;
    while (!fifo_empty(src)) {
        if (fifo_full(dst)) {
            printf(PMU_PREFIX "Pump stalled: dst full (%s)\n", PMU_COORDS(p), name);
            break;
        }
        fifo_deq(src, &m);
        fifo_enq(dst, m);
    }
}

static inline void pmu_apply_regs(PMU *p) {
    #define X(T,F) if (p->set.F##_set) p->cur.F = p->next.F;
    PMU_REG_FIELDS(X)
    #undef X
}

void pmu_tick_commit(PMU *p, PMU *nb[DIRS]) {
    // Pump neighbor ports — no-ops when FIFOs are empty (which they always
    // are in this simplified version), but keeps wiring compatible.
    for (int d = 0; d < DIRS; ++d) {
        PMU *q = nb[d];
        if (!q) continue;
        int od = opposite_dir(d);
        if (od < 0 || od >= DIRS) continue;
        pump(p, &p->ports.out_req_space[d], &q->ports.in_req_space[od], "space request");
        pump(p, &p->ports.out_req_data[d],  &q->ports.in_req_data[od],  "data request");
        pump(p, &p->ports.out_rsp_space[d], &q->ports.in_rsp_space[od], "space response");
        pump(p, &p->ports.out_dealloc[d],   &q->ports.in_dealloc[od],   "deallocation");
        pump(p, &p->ports.out_upd[d],       &q->ports.in_upd[od],       "update");
    }
    pump(p, &p->ports.out_mem_read, &p->ports.in_mem_read, "mem read");

    pmu_apply_regs(p);
    p->cycle++;
}
