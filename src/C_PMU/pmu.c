// pmu.c (core idea) ------------------------------------------
#include "pmu.h"
#include <string.h>
#include <stdint.h>
#include "off_chip.h"

uint32_t fifo_epoch = 0;

typedef struct { StopToken new_st; bool emit; } StopEval;
static inline StopEval processStopToken(StopToken st, StopToken rank) {
    if (st.st >= rank.st) return (StopEval) { (StopToken) { st.st - rank.st }, true };
    return (StopEval) { (StopToken) { st.st }, false };
}

// Sentinel address used to indicate "do not link next" after a stream emits
static inline StorageAddr pmu_bogus_prev(void) {
    Coords c = { 0, 0 };
    StorageAddr a = { -2, 0, c };
    return a;
}

static inline void pmu_end_self_load_once(PMU* p) {
    if (!p->set.self_load_active_set) WIRE_SET(p, self_load_active, false);
    if (!p->set.self_load_token_set)  WIRE_SET(p, self_load_token, (TokID)MAX_ENTRIES);
}

static inline void pmu_reset_set_metadata(PMU* p, uint16_t set) {
    // Clear frame-level link info
    for (int f = 0; f < FRPS; ++f) {
        p->mems.next_valid[set][f] = false;
    }
}

void pmu_init(PMU* p, Coords c, StopToken rank, ArbitrationPolicy a, SpacePolicy s){
    memset(p, 0, sizeof(*p));
    p->coords=c; p->rank=rank; p->arb=a; p->space=s;
    for (int d=0; d<DIRS; ++d){
        fifo_init(&p->ports.in_req_space[d]);  fifo_init(&p->ports.out_req_space[d]);
        fifo_init(&p->ports.in_rsp_space[d]);  fifo_init(&p->ports.out_rsp_space[d]);
        fifo_init(&p->ports.in_req_data[d]);   fifo_init(&p->ports.out_req_data[d]);
        fifo_init(&p->ports.in_dealloc[d]);    fifo_init(&p->ports.out_dealloc[d]);
        fifo_init(&p->ports.in_upd[d]);        fifo_init(&p->ports.out_upd[d]);
    }
    fifo_init(&p->ports.noc_data_in); fifo_init(&p->ports.noc_data_out);
    fifo_init(&p->ports.in_mem_read); fifo_init(&p->ports.out_mem_read);
    fifo_init(&p->ports.data_in); fifo_init(&p->ports.data_out);
    fifo_init(&p->ports.token_in); fifo_init(&p->ports.token_out);
    offchip_buffer_init(p);
    PMU_SET(p, off_chip_ready, false);
    PMU_SET(p, off_chip_in_progress, false);
    PMU_SET(p, dealloc_walk_active, false);
    PMU_SET(p, prev, pmu_bogus_prev());
    PMU_SET(p, self_load_active, false);
    PMU_SET(p, self_load_token, (TokID)MAX_ENTRIES);
    // PMU_SET(p, self_load_dealloc_queued, false);
    token_counter_init(&p->tc);

    // init internal token queues + stream builder
    tokres_init(&p->reserve_q);
    tokd_init(&p->dealloc_q);
    p->sb_active = false;
    p->sb_first  = pmu_bogus_prev();
    p->sb_prev   = pmu_bogus_prev();
    p->store_tok_valid = false;
    p->store_tok = (TokID)MAX_ENTRIES;

    for (int sidx=0; sidx<SETS; ++sidx) p->mems.set_free[sidx]=true;
    p->cur.prev = (StorageAddr){0,0,p->coords};
}

static inline bool pmu_request_self_dealloc(PMU* p, TokID tid) {
    printf(PMU_PREFIX "Requesting self dealloc of token %d\n", PMU_COORDS(p), tid);
    // Only enqueue dealloc for the currently active self-load token, and only once.
    if (tokd_full(&p->dealloc_q)) return false;
    tokd_enq(&p->dealloc_q, tid);
    printf(PMU_PREFIX "Enqueued self dealloc of token %d\n", PMU_COORDS(p), tid);
    return true;
}


void pmu_begin_tick(PMU* p){
    memset(&p->next, 0, sizeof(p->next));
    memset(&p->set,  0, sizeof(p->set));
    memset(&p->wires,    0, sizeof(p->wires));
    memset(&p->wires_valid,  0, sizeof(p->wires_valid));
    p->mp = (MemReadPort){0};
    p->upd.n = 0;
}

//
// Phase helpers: each reads ONLY inbox + state, enqueues to outboxes,
// and sets next-state flags. No neighbor’s inbox is touched directly.
//
static void ph_allocate_or_request_space(PMU* p) {
    if (!NOW_FLAG(p, have_next_free) && !NOW_FLAG(p, space_req_in_flight)) {
        uint16_t set;
        if (p->space.alloc_set(p->space.ctx, &set)) {
            WIRE_SET(p, have_next_free, true);
            WIRE_SET(p, next_free, ((StorageAddr){set, 0, p->coords}));
        } else if (BFS_DEPTH > 0) {
            bool sent = false;
            int num_reqs = 0;
            for (int i = 0; i < DIRS; ++i) {
                if (!p->mems.has_nb[i]) continue;
                if (!fifo_full(&p->ports.out_req_space[i])) { fifo_enq(&p->ports.out_req_space[i], msg_req_space(p->coords)); sent = true; num_reqs++; }
            }
            WIRE_SET(p, num_space_reqs, num_reqs);
            WIRE_SET(p, space_req_in_flight, sent);
        }
    }
}

static void ph_receive_space_responses(PMU* p) {
    // Drain any in_rsp_space[*]; pick first YES as next_free; defer others as deallocs
    int num_resps = 0;
    for (int d=0; d<DIRS; ++d) {
        Message m;
        if (!fifo_empty(&p->ports.out_dealloc[d]) || (!fifo_take_tag(&p->ports.in_rsp_space[d], MSG_RSP_SPACE_YES, &m) &&
        !fifo_take_tag(&p->ports.in_rsp_space[d], MSG_RSP_SPACE_NO,  &m))) continue;
        num_resps++;
        if (m.tag==MSG_RSP_SPACE_YES && (!NOW_FLAG(p, have_next_free))) {
            WIRE_SET(p, have_next_free, true);
            WIRE_SET(p, next_free, ((StorageAddr){m.loc.set, 0, m.loc.coords}));
        } else if (m.tag==MSG_RSP_SPACE_YES) {
            // extra YES → return dealloc to sender
            printf(PMU_PREFIX "Received extra YES for set %d from (%d, %d), sending dealloc\n", PMU_COORDS(p), m.loc.set, m.origin.x, m.origin.y); fflush(stdout);
            fifo_enq(&p->ports.out_dealloc[d], msg_dealloc(p->coords, m.loc, m.origin));
        }
    }
    if (PMU_GET(p, num_space_rsps) && PMU_GET(p, num_space_rsps) + num_resps >= NOW_FLAG(p, num_space_reqs)){
        WIRE_SET(p, space_req_in_flight, false);
        num_resps = 0;
        WIRE_SET(p, num_space_reqs, 0);
        if (PMU_GET(p, free_space_needs_resp)) { // needs to forward response
            PMU_SET(p, free_space_needs_resp, false);
            if (NOW_FLAG(p, have_next_free)) {
                fifo_enq(&p->ports.out_rsp_space[PMU_GET(p, free_space_response_dir)], msg_rsp_yes(p->coords, PMU_GET(p, next_free)));
            } else {
                fifo_enq(&p->ports.out_rsp_space[PMU_GET(p, free_space_response_dir)], msg_rsp_no(p->coords));
            }
            PMU_SET(p, free_space_response_dir, DIR_NONE);
            WIRE_SET(p, have_next_free, false);
        } else {
            // Nothing needs to be done here UNLESS we want to do OFF CHIP STUFF
            if (!NOW_FLAG(p, have_next_free)) {
                printf("[PMU %d, %d] OUT OF ON-CHIP SPACE, SETTING TO OFF CHIP (start_idx=%d)\n", p->coords.x, p->coords.y, p->buf.next_free); fflush(stdout);
                WIRE_SET(p, have_next_free, true);
                // Use off-chip buffer index in the frame field when set == -1
                WIRE_SET(p, next_free, ((StorageAddr){-1, (int16_t)p->buf.next_free, p->coords}));
            } 
        }
    } else {
        num_resps += PMU_GET(p, num_space_rsps);
    }
    PMU_SET(p, num_space_rsps, num_resps);
}

// ------------------------------------------------------------
// Token service phase (single writer to token_counter per cycle):
// 1) service one pending dealloc request (preferred)
// 2) otherwise, refill reserve_q by allocating one token if space exists
// ------------------------------------------------------------
static void ph_token_counter_service(PMU* p) {
    // Prefer deallocation (frees pressure), at most one write per cycle.
    if (!tokd_empty(&p->dealloc_q)) {
        TokID tid = tokd_deq(&p->dealloc_q);
        pmu_check_token_id(tid, "dealloc_q.tid");
        if (!token_counter_is_free(&p->tc, tid)) {
            // This performs the *only* token_counter_deallocate() call.
            PMU_ASSERT(token_counter_deallocate(&p->tc, tid));
            p->mems.first_valid[tid] = false;
            pmu_enqueue_dealloc_walk(p, p->mems.first_entry[tid]);
            printf(PMU_PREFIX "Deallocated token %d from dealloc_q, enqueued dealloc walk\n", PMU_COORDS(p), tid);
        }
        return;
    }

    // Refill reserve tokens for STORE
    if (tokres_full(&p->reserve_q)) return;
    uint32_t new_tok;
    if (token_counter_allocate(&p->tc, &new_tok)) {
        printf(PMU_PREFIX "Allocated and enqueued new token %d for store\n", PMU_COORDS(p), new_tok);
        p->mems.first_valid[new_tok] = false;
        tokres_enq(&p->reserve_q, (TokID)new_tok);
    }
}


static void ph_store_from_self_or_neighbor(PMU* p) {
    // Priority: local data in first, then neighbor STORE messages (FIFO order per dir)
    // Opportunistic local-space recheck: if idle and currently using off-chip next_free,
    // occasionally re-attempt to allocate a local on-chip set to prefer on-chip storage.
    {
        bool idle_for_store = fifo_empty(&p->ports.data_in) && fifo_empty(&p->ports.noc_data_in);
        StorageAddr nf = PMU_GET(p, next_free);
        if (idle_for_store && NOW_FLAG(p, have_next_free) && !coords_eq(&nf.coords, &p->coords)) {
            // Recheck every few cycles to avoid churn
            const int RECHECK_PERIOD = 8;
            if ((int)(p->cycle % RECHECK_PERIOD) == 0) {
                uint16_t set;
                if (p->space.alloc_set(p->space.ctx, &set)) {
                    WIRE_SET(p, have_next_free, true);
                    WIRE_SET(p, next_free, ((StorageAddr){set, 0, p->coords}));
                }
            }
        }
    }
    // 1) local STORE (from data_in)
    Message m;
    if (!fifo_peek(&p->ports.data_in, &m)) {
        // No message in data_in, skip to neighbor STORE handling
        goto handle_neighbor_store;
    }
    if (m.tag != MSG_DATA) {
        printf("[PMU %d, %d] received non-DATA message on data_in. Msg is %d\n", p->coords.x, p->coords.y, m.tag);
        return;
    }
    StopEval se = processStopToken(m.data.st, p->rank);
    m.data.st = se.new_st;
    if (se.emit && fifo_full(&p->ports.token_out)) {
        printf(PMU_PREFIX "OUTPUT FULL, NOT STORING\n", PMU_COORDS(p));
        return;
    }

    // Start-of-stream: must have a reserved token ready.
    if (!p->sb_active && !p->store_tok_valid) {
        if (tokres_empty(&p->reserve_q)) {
            printf(PMU_PREFIX "Cannot start stream: no reserved token\n", PMU_COORDS(p));
            return;
        }
        p->store_tok = tokres_deq(&p->reserve_q);
        p->store_tok_valid = true;
        p->sb_active = true;
        p->sb_first = pmu_bogus_prev();
        p->sb_prev  = pmu_bogus_prev();
    }
    
    bool upd_neighbor_cond = !coords_eq(&PMU_GET(p, prev).coords, &p->coords) && PMU_GET(p, prev).frame == FRPS - 1;
    int prev_neigh_idx = routing_direction(&p->coords, &PMU_GET(p, prev).coords);
    if (upd_neighbor_cond) pmu_check_dir(prev_neigh_idx, "prev_neigh_idx(store-self)");

    bool starting_new_stream = (!p->sb_active) || (PMU_GET(p, prev).set == -2);

    if (NOW_FLAG(p, have_next_free) && (!upd_neighbor_cond || fifo_empty(&p->ports.noc_data_out))) {
        if (!fifo_take_tag(&p->ports.data_in, MSG_DATA, &m)) {
            goto handle_neighbor_store;
        }
        printf(PMU_PREFIX "handling STORE from self (st=%d)\n", PMU_COORDS(p), m.data.st.st);
        StorageAddr loc = NOW_FLAG(p, next_free);
        // actually do the store (to self or neighbor)
        int curr_neigh_idx = routing_direction(&p->coords, &loc.coords);
        if (!coords_eq(&loc.coords, &p->coords)) pmu_check_dir(curr_neigh_idx, "curr_neigh_idx(store-self)");
        if (!coords_eq(&loc.coords, &p->coords) && fifo_full(&p->ports.noc_data_out)) {return;} // cannot send to neighbor if their fifo is full
        if (!coords_eq(&loc.coords, &p->coords)) {
            printf(PMU_PREFIX "SENT STORE DATA TO NEIGHBOR %d, %d for loc %d, %d, with upd_neighbor_cond: %d\n", PMU_COORDS(p), loc.coords.x, loc.coords.y, loc.set, loc.frame, upd_neighbor_cond);
            fifo_enq(&p->ports.noc_data_out, msg_store(p->coords, loc, (TaggedTile) { .t=m.data.t, .st=m.data.st }, loc.coords));
        } else {
            if (loc.set == -1) {
                printf(PMU_PREFIX "STORING DATA OFF-CHIP buf=%p, count@%p, next_free@%p, next_free=%d, count=%d\n", PMU_COORDS(p), (void*)&p->buf, (void*)&p->buf.count, (void*)&p->buf.next_free, p->buf.next_free, p->buf.count);
                offchip_store(p, (TaggedTile) { .t=m.data.t, .st=m.data.st });
            } else {
                pmu_check_onchip_addr(p, loc, "store(self)->mem");
                printf(PMU_PREFIX "STORING DATA ON-CHIP to mem[set=%d][frame=%d], st=%d, tile[0:3]=%04x %04x %04x %04x\n", 
                       PMU_COORDS(p), loc.set, loc.frame, m.data.st.st,
                       m.data.t.word[0], m.data.t.word[1], m.data.t.word[2], m.data.t.word[3]);
                p->mems.mem[loc.set][loc.frame] = (TaggedTile) { .t=m.data.t, .st=m.data.st };
            }
        }
        // Token assignment: allocate on first store in a chain; otherwise continue with current token
        TokID tok = p->store_tok;
        pmu_check_token_id(tok, "store_tok");
        if (p->store_tok_valid) {
            // Link locally when applicable
            if (p->sb_prev.set != -2 && coords_eq(&PMU_GET(p, prev).coords, &p->coords) && !storage_addr_eq(&loc, &PMU_GET(p, prev))) {
                printf(PMU_PREFIX "Staging link local between (%d, %d), %d, %d -> (%d, %d), %d, %d\n", PMU_COORDS(p), PMU_GET(p, prev).coords.x, PMU_GET(p, prev).coords.y, PMU_GET(p, prev).set, PMU_GET(p, prev).frame, loc.coords.x, loc.coords.y, loc.set, loc.frame);
                pmu_stage_link(p, PMU_GET(p, prev), loc);
            } 
            if (upd_neighbor_cond) {
                printf(PMU_PREFIX "UPDATING LINK at neighbor (%d, %d) for prev loc: %d,%d to new loc (%d, %d) %d,%d\n", 
                       PMU_COORDS(p), PMU_GET(p, prev).coords.x, PMU_GET(p, prev).coords.y, PMU_GET(p, prev).set, PMU_GET(p, prev).frame, loc.coords.x, loc.coords.y, loc.set, loc.frame);
                fifo_enq(&p->ports.out_upd[prev_neigh_idx], msg_upd_next(p->coords, PMU_GET(p, prev), loc, PMU_GET(p, prev).coords));
            }
        }
        // Stream builder first element
        if (p->sb_first.set == -2) p->sb_first = loc;
        p->sb_prev = loc;

        // If this element emits (final of stream), set prev to a sentinel
        if (se.emit) {
            PMU_SET(p, prev, pmu_bogus_prev());
            // Publish already-reserved token: no allocation here.
            p->mems.first_entry[tok] = p->sb_first;
            p->mems.first_valid[tok] = true;
            fifo_enq(&p->ports.token_out, msg_token(p->coords, tok, true, se.new_st));

            // reset builder/token
            p->sb_active = false;
            p->sb_first = pmu_bogus_prev();
            p->sb_prev  = pmu_bogus_prev();
            p->store_tok_valid = false;
            p->store_tok = (TokID)MAX_ENTRIES;    
            printf(PMU_PREFIX "Emitting token %d\n", PMU_COORDS(p), tok);       
        } else {
            PMU_SET(p, prev, loc);
        }
        // advance frame or release set
        bool full = ((loc.set != -1 && (loc.frame+1)>=FRPS) || se.emit);
        if (full) {
            WIRE_SET(p, have_next_free, false);
        } else {
            StorageAddr nf = loc;
            if (loc.set == -1) {
                // For off-chip, advance to the current buffer next_free index
                nf.frame = (int16_t)p->buf.next_free;
            } else {
                nf.frame++;
            }
            WIRE_SET(p, next_free, nf);
        }
        return;
    }

handle_neighbor_store:
    {
        // 2) neighbor STORE
        Message n;
        if (!fifo_take_tag(&p->ports.noc_data_in, MSG_STORE, &n)) {
            return;
        }

        StorageAddr loc=n.dw.loc;
        printf(PMU_PREFIX "STORING DATA FOR NEIGHBOR at loc %d,%d\n", PMU_COORDS(p), loc.set, loc.frame);
        p->mems.mem[loc.set][loc.frame] = n.dw.data; // (optionally, stage write)
        if (loc.frame>0) {
            StorageAddr prev=(StorageAddr){loc.set,(uint16_t)(loc.frame-1),loc.coords};
            // StorageAddr loc=(StorageAddr){loc.set,(uint16_t)(loc.frame), prev.coords};
            pmu_stage_link(p, prev, loc);
            printf(PMU_PREFIX "Staging link neighbors between (%d, %d), %d, %d -> (%d, %d), %d, %d\n", PMU_COORDS(p), prev.coords.x, prev.coords.y, prev.set, prev.frame, loc.coords.x, loc.coords.y, loc.set, loc.frame);
        } 
        return;
    }
}

static void directions_to_forward_space_requests(int from_dir, bool out[4]) {
    if (from_dir == N) { out[0]=false; out[1]=true;  out[2]=false; out[3]=false; } // N: S
    else if (from_dir == S) { out[0]=true;  out[1]=false; out[2]=false; out[3]=false; } // S: N
    else if (from_dir == W) { out[0]=true;  out[1]=true;  out[2]=false; out[3]=true;  } // W: N, S, E
    else if (from_dir == E) { out[0]=true;  out[1]=true;  out[2]=true;  out[3]=false; } // E: N, S, W
    else { out[0]=false; out[1]=false; out[2]=false; out[3]=false; }
}

static bool forward_request_for_data(PMU* p, int from_dir, Message m) {
    bool fwd[4];
    directions_to_forward_space_requests(from_dir, fwd);
    int reqs_sent = 0;
    for (int d=0; d<DIRS; ++d) {
        if (fwd[d] && p->mems.has_nb[d] && !fifo_full(&p->ports.out_req_space[d])) {
            fifo_enq(&p->ports.out_req_space[d], m);
            reqs_sent++;
        }
    }
    if (reqs_sent > 0) {
        WIRE_SET(p, num_space_reqs, reqs_sent);
        WIRE_SET(p, space_req_in_flight, true);
        PMU_SET(p, free_space_response_dir, from_dir);
        PMU_SET(p, free_space_needs_resp, true);
        return true;
    }
    return false;
}

static void ph_recv_space_request_and_respond(PMU* p) { 
    // drain incoming space requests and respond using policy
    for (int i=0;i<DIRS;++i) {
        int d = (PMU_GET(p, rr_space) + i) % DIRS;
        Message m;
        if (fifo_empty(&p->ports.out_rsp_space[d]) && fifo_take_tag(&p->ports.in_req_space[d], MSG_REQ_SPACE, &m)) {
            Message m2;
            if ((fifo_peek(&p->ports.data_in,&m2) && m2.tag==MSG_DATA) || (NOW_FLAG(p, have_next_free) && PMU_GET(p, next_free).frame != 0 && coords_eq(&PMU_GET(p, next_free).coords, &p->coords))) { // storing data for self
                if (!NOW_FLAG(p, space_req_in_flight) && m.current_depth < BFS_DEPTH) { // forward request for data
                    m.current_depth++;
                    if (!forward_request_for_data(p, d, m)) { 
                        fifo_enq(&p->ports.out_rsp_space[d], msg_rsp_no(p->coords));
                    }
                } else {
                    fifo_enq(&p->ports.out_rsp_space[d], msg_rsp_no(p->coords));
                }
            } else if (NOW_FLAG(p, have_next_free) && coords_eq(&PMU_GET(p, next_free).coords, &p->coords) && PMU_GET(p, next_free).set != -1) { // can give away our free set
                fifo_enq(&p->ports.out_rsp_space[d], msg_rsp_yes(p->coords, PMU_GET(p, next_free)));
                WIRE_SET(p, have_next_free, false);
            } else { // other cases just say no
                if (!NOW_FLAG(p, space_req_in_flight) && m.current_depth < BFS_DEPTH) { // forward request for data
                    m.current_depth++;
                    if (!forward_request_for_data(p, d, m)) {
                        fifo_enq(&p->ports.out_rsp_space[d], msg_rsp_no(p->coords));
                    }
                } else {
                    fifo_enq(&p->ports.out_rsp_space[d], msg_rsp_no(p->coords));
                }
            }
            PMU_SET(p, rr_space, (d + 1) % DIRS);
            return;
        }
    }
}

static void ph_dealloc_walk(PMU* p) {
    // Compute next state locally, then commit at end (single write per reg per cycle).
    bool active = PMU_GET(p, dealloc_walk_active);
    StorageAddr addr = PMU_GET(p, dealloc_walk_addr);

    // ---- 1) Handle at most one incoming dealloc-walk message (RET preferred) ----
    for (int i = 0; i < DIRS; ++i) {
        int d = (PMU_GET(p, rr_dealloc_walk) + i) % DIRS;
        Message m;

        if (fifo_take_tag(&p->ports.in_dealloc[d], MSG_DEALLOC, &m)) {
            if (!coords_eq(&m.target, &p->coords)) {
                int dir = routing_direction(&p->coords, &m.target);
                if (!fifo_full(&p->ports.out_dealloc[dir])) fifo_enq(&p->ports.out_dealloc[dir], m);
                return;
            }
            StorageAddr a = m.loc;
            p->space.free_set(p->space.ctx, a.set);
            pmu_reset_set_metadata(p, a.set);
            return;
        }

        if (fifo_take_tag(&p->ports.in_dealloc[d], MSG_DEALLOC_WALK_RET, &m)) {
            if (!coords_eq(&m.target, &p->coords)) {
                int dir = routing_direction(&p->coords, &m.target);
                if (!fifo_full(&p->ports.out_dealloc[dir])) fifo_enq(&p->ports.out_dealloc[dir], m);
                return;
            }
            if (!m.has_next) {
                active = false;
            } else {
                active = true;
                addr = m.loc;
            }
            break;
        }

        if (fifo_take_tag(&p->ports.in_dealloc[d], MSG_DEALLOC_WALK_REQ, &m)) {
            if (!coords_eq(&m.target, &p->coords)) {
                int dir = routing_direction(&p->coords, &m.target);
                if (!fifo_full(&p->ports.out_dealloc[dir])) fifo_enq(&p->ports.out_dealloc[dir], m);
                return;
            }

            StorageAddr cur = m.loc;
            StorageAddr next = cur;
            bool has_next = true;

            while (has_next && coords_eq(&cur.coords, &p->coords)) {
                StorageAddr candidate = p->mems.next_ptr[cur.set];
                for (int f = 0; f < FRPS; ++f) {
                    if (!p->mems.next_valid[cur.set][f]) {
                        printf(PMU_PREFIX "Dealloc-walk: no next for set %d frame %d\n",
                               PMU_COORDS(p), cur.set, f);
                        has_next = false;
                        break;
                    }
                    p->mems.next_valid[cur.set][f] = false;
                }
                p->space.free_set(p->space.ctx, cur.set);
                pmu_reset_set_metadata(p, cur.set);
                printf(PMU_PREFIX "Dealloc-walk: freed set %d\n", PMU_COORDS(p), cur.set);

                if ((int)candidate.set == -1 || !coords_eq(&candidate.coords, &p->coords)) {
                    next = candidate;
                    break;
                }
                cur = candidate;
            }

            int dir_back = routing_direction(&p->coords, &m.origin);
            if (!fifo_full(&p->ports.out_dealloc[dir_back])) {
                fifo_enq(&p->ports.out_dealloc[dir_back],
                         msg_dealloc_walk_ret(p->coords, next, m.origin, has_next));
            }
            return;
        }
    }
    PMU_SET(p, rr_dealloc_walk, (PMU_GET(p, rr_dealloc_walk) + 1) % DIRS);

    // ---- 2) If idle, start next pending walk ----
    if (!active) {
        StorageAddr start;
        if (pmu_pop_dealloc_walk(p, &start)) {
            active = true;
            addr = start;
        }
    }

    // ---- 3) Advance local walk by at most one step ----
    if (active) {
        printf(PMU_PREFIX "Deallocation walk active\n", PMU_COORDS(p));
        StorageAddr a = addr;

        if ((int)a.set == -1) {
            if (a.frame >= 0 && a.frame < BUFFER_SIZE && p->buf.next_valid[a.frame]) {
                StorageAddr next_seg = p->buf.next_ptr[a.frame];
                addr = next_seg;
                printf(PMU_PREFIX "Dealloc-walk: skipping off-chip frame %d, advancing to (%d,%d) set=%d frame=%d\n",
                       PMU_COORDS(p), a.frame, next_seg.coords.x, next_seg.coords.y, next_seg.set, next_seg.frame);
            } else {
                active = false;
                printf(PMU_PREFIX "Dealloc-walk: off-chip frame %d has no next, ending walk\n", PMU_COORDS(p), a.frame);
            }
        } else if (!coords_eq(&a.coords, &p->coords)) {
            printf(PMU_PREFIX "Dealloc-walk: remote segment at (%d, %d), sending request\n",
                   PMU_COORDS(p), a.coords.x, a.coords.y);
            int dir = routing_direction(&p->coords, &a.coords);
            if (!fifo_full(&p->ports.out_dealloc[dir])) {
                fifo_enq(&p->ports.out_dealloc[dir], msg_dealloc_walk_req(p->coords, a, a.coords));
            }
        } else {
            StorageAddr next = p->mems.next_ptr[a.set];
            bool has_next = true;
            for (int f = 0; f < FRPS; ++f) {
                if (!p->mems.next_valid[a.set][f]) {
                    printf(PMU_PREFIX "Dealloc-walk: no next set after %d\n", PMU_COORDS(p), a.set);
                    has_next = false;
                    break;
                }
                p->mems.next_valid[a.set][f] = false;
            }
            p->space.free_set(p->space.ctx, a.set);
            pmu_reset_set_metadata(p, a.set);
            printf(PMU_PREFIX "Deallocated set %d\n", PMU_COORDS(p), a.set);

            if (!has_next) {
                active = false;
            } else {
                addr = next;
                if (coords_eq(&next.coords, &p->coords)) {
                    printf(PMU_PREFIX "Dealloc-walk: continuing locally to set %d\n", PMU_COORDS(p), next.set);
                } else {
                    printf(PMU_PREFIX "Dealloc-walk: next segment remote at (%d, %d), set %d\n",
                           PMU_COORDS(p), next.coords.x, next.coords.y, next.set);
                }
            }
        }
    }

    // ---- 4) Commit reg updates (single write each) ----
    if (active != PMU_GET(p, dealloc_walk_active)) {
        PMU_SET(p, dealloc_walk_active, active);
    }
    if (active && (addr.set != PMU_GET(p, dealloc_walk_addr).set ||
                   addr.frame != PMU_GET(p, dealloc_walk_addr).frame ||
                   !coords_eq(&addr.coords, &PMU_GET(p, dealloc_walk_addr).coords))) {
        PMU_SET(p, dealloc_walk_addr, addr);
    }
}

static void ph_load_for_self_or_neighbor(PMU* p) {
    if (!fifo_empty(&p->ports.out_mem_read)) {return;} // don't respond if there's no way to issue a memory read
    // handle ongoing load requests first
    if (NOW_VAL(p, self_load_active) && !PMU_GET(p, data_req_in_flight)) {
        printf(PMU_PREFIX "Load in progress was true, continuing load with next set %d, frame %d\n", PMU_COORDS(p), PMU_GET(p, next_load_addr.addr.set), PMU_GET(p, next_load_addr.addr.frame));
        StorageAddr loc = PMU_GET(p, next_load_addr).addr;
        bool deallocate = PMU_GET(p, next_load_addr).deallocate;
        StopToken st = PMU_GET(p, next_load_addr).st;
        if (!coords_eq(&loc.coords, &p->coords) && !PMU_GET(p, off_chip_in_progress) && !PMU_GET(p, off_chip_ready)) {
            printf(PMU_PREFIX "Load going to neighbor (%d, %d)\n", PMU_COORDS(p), loc.coords.x, loc.coords.y);
            if (!fifo_empty(&p->ports.out_req_data[routing_direction(&p->coords, &loc.coords)])) goto end_of_ongoing_loads; // can't enqueue yet
            fifo_enq(&p->ports.out_req_data[routing_direction(&p->coords, &loc.coords)], msg_load_req(p->coords, loc, deallocate, loc.coords, PMU_GET(p, next_load_addr).orig_token));
            WIRE_SET(p, data_req_in_flight, true);
            return;
        }
        printf(PMU_PREFIX "Load for off chip, loc.set %d, off_chip_in_progress %d, off_chip_ready %d\n", PMU_COORDS(p), loc.set, PMU_GET(p, off_chip_in_progress), PMU_GET(p, off_chip_ready));
        if (loc.set == -1 || PMU_GET(p, off_chip_in_progress) || PMU_GET(p, off_chip_ready)) {
            if (!PMU_GET(p, off_chip_in_progress) && !PMU_GET(p, off_chip_ready)) {
                printf(PMU_PREFIX "OFF CHIP Starting new load\n", PMU_COORDS(p));
                offchip_pipeline_read(p, &p->offchip_read_result, deallocate);
                WIRE_SET(p, off_chip_in_progress, true);
            } else if (PMU_GET(p, off_chip_ready) && !fifo_full(&p->ports.data_out)) {
                // If off-chip is ready, we can process the read result
                if (PMU_GET(p, off_chip_load_num_read) < PMU_GET(p, off_chip_load_num_total)) {
                    printf(PMU_PREFIX "LOADING DATA off-chip read result for load %d\n", PMU_COORDS(p), PMU_GET(p, off_chip_load_num_read));
                    PMU_BOUNDS_CHECK_I((int)PMU_GET(p, off_chip_load_num_read), NUM_OFF_CHIP_PIPELINED, "offchip_read_result index");
                    fifo_enq(&p->ports.data_out, msg_data(p->coords, p->offchip_read_result.out[PMU_GET(p, off_chip_load_num_read)].t, p->offchip_read_result.out[PMU_GET(p, off_chip_load_num_read)].st));
                    if (p->offchip_read_result.next_valid[PMU_GET(p, off_chip_load_num_read)]) {
                        printf(PMU_PREFIX "OFF CHIP Initializing next load of loc (%d, %d) %d %d with orig_token %d\n", PMU_COORDS(p), p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].coords.x, p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].coords.y, p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].set, p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].frame, PMU_GET(p, next_load_addr).orig_token);
                        PMU_SET(p, next_load_addr, ((LoadState) { .addr = p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)], .deallocate = deallocate, .st = st, .orig_token = PMU_GET(p, next_load_addr).orig_token, .requestor = p->coords }));
                    } else {
                        printf(PMU_PREFIX "OFF CHIP First load complete, deallocated token %d\n", PMU_COORDS(p), PMU_GET(p, next_load_addr).orig_token);
                        pmu_check_token_id((TokID)PMU_GET(p, next_load_addr).orig_token, "orig_token(deallocate offchip self-load)");
                        TokID tid = PMU_GET(p, next_load_addr).orig_token;
                        // Request dealloc exactly once at the final data_out beat site.
                        // We already enqueued the last beat above; now enqueue the request.
                        if (deallocate) pmu_request_self_dealloc(p, tid);
                        pmu_end_self_load_once(p);
                    }
                    if (PMU_GET(p, off_chip_load_num_read) == PMU_GET(p, off_chip_load_num_total) - 1) {
                        PMU_SET(p, off_chip_ready, false);
                        PMU_SET(p, off_chip_load_num_read, 0);
                        printf(PMU_PREFIX "Off-chip load complete\n", PMU_COORDS(p));
                    } else {
                        PMU_SET(p, off_chip_load_num_read, PMU_GET(p, off_chip_load_num_read) + 1);
                    }
                }
            } 
            return;
        }
        printf(PMU_PREFIX "Issuing mem_read for self load at loc %d, %d, with orig_token %d\n", PMU_COORDS(p), loc.set, loc.frame, PMU_GET(p, next_load_addr).orig_token);
        pmu_check_onchip_addr(p, loc, "load(self):next_valid");
        fifo_enq(&p->ports.out_mem_read, msg_mem_read(p->coords, MR_FromLoadSelf, loc, deallocate, st, p->coords, PMU_GET(p, next_load_addr).orig_token));
        StorageAddr n = loc.frame == FRPS-1 ? (pmu_check_onchip_addr(p, loc, "load(self):next_ptr"), p->mems.next_ptr[loc.set])
                                            : (StorageAddr){.coords = loc.coords, .set = loc.set, .frame = loc.frame + 1};
                                            PMU_SET(p, next_load_addr, ((LoadState){.addr = n, .deallocate = deallocate, .st = PMU_GET(p, next_load_addr).st, .orig_token = PMU_GET(p, next_load_addr).orig_token, .requestor = p->coords}));
        pmu_check_onchip_addr(p, loc, "load(self)->mem_read");
        // pmu_check_onchip_addr(p, loc, "load(self):next_valid");
        if (!p->mems.next_valid[loc.set][loc.frame]) {
            // Tail reached: do not issue another mem_read for a non-existent next frame
            printf(PMU_PREFIX "Load complete\n", PMU_COORDS(p));
            return; // do not enqueue mem_read; we're done
        } 
    }

    end_of_ongoing_loads: ;

    // handle incoming load requests second (neighbor wants data)
    bool hasLoadForNeighbor = false;
    StorageAddr loc;
    bool deallocate;
    Coords original_requestor;
    TokID original_requestor_token;
    if (PMU_GET(p, loading_for_neighbor)) {
        printf(PMU_PREFIX "Continuing load for neighbor\n", PMU_COORDS(p));
        hasLoadForNeighbor = true;
        loc = PMU_GET(p, next_load_for_neighbor).addr;
        deallocate = PMU_GET(p, next_load_for_neighbor).deallocate;
        original_requestor = PMU_GET(p, next_load_for_neighbor).requestor;
        original_requestor_token = PMU_GET(p, next_load_for_neighbor).orig_token;
    } else {
        for (int i=0;i<DIRS;++i) {
            int d=(PMU_GET(p, rr_reqdata)+i)%DIRS;
            Message m;
            if (!can_forward_message(p, &p->ports.in_req_data[d], p->ports.out_req_data)) {
                continue;
            }
            if (fifo_take_tag(&p->ports.in_req_data[d], MSG_REQ_LOAD, &m)) {
                if (!coords_eq(&m.loc.coords, &p->coords)) { // forward the dealloc
                    int dir = routing_direction(&p->coords, &m.loc.coords);
                    fifo_enq(&p->ports.out_req_data[dir], m);
                } else {
                    loc = m.req.loc;
                    deallocate = m.req.deallocate;
                    hasLoadForNeighbor = true;
                    original_requestor = m.origin;
                    original_requestor_token = m.req.token;
                }
            }
            PMU_SET(p, rr_reqdata, (d + 1) % DIRS);
            break;
        }
    }
    if (hasLoadForNeighbor) {
        if (!pmu_is_offchip_addr(loc) && coords_eq(&loc.coords, &p->coords)) pmu_check_onchip_addr(p, loc, "load(neighbor)->mem_read");
        fifo_enq(&p->ports.out_mem_read, msg_mem_read(p->coords, MR_FromReq, loc, deallocate, (StopToken) {0}, original_requestor, original_requestor_token));
        StorageAddr next = loc.frame == FRPS-1 ? (pmu_check_onchip_addr(p, loc, "load(neighbor):next_ptr"), p->mems.next_ptr[loc.set])
        : (StorageAddr){.coords = loc.coords, .set = loc.set, .frame = loc.frame + 1};
        printf(PMU_PREFIX "Loading for neighbor. Next load is has_next: %d at PMU (%d, %d), %d, %d\n", PMU_COORDS(p), p->mems.next_valid[loc.set][loc.frame], next.coords.x, next.coords.y, next.set, next.frame);
        if (!pmu_is_offchip_addr(loc)) pmu_check_onchip_addr(p, loc, "load(neighbor):next_valid");
        if (p->mems.next_valid[loc.set][loc.frame] && coords_eq(&next.coords, &p->coords)) {
            PMU_SET(p, loading_for_neighbor, true);
            PMU_SET(p, next_load_for_neighbor, ((LoadState) { .addr = next, .deallocate = deallocate, .st = {0}, .orig_token = original_requestor_token, .requestor = original_requestor }));
        } else {
            PMU_SET(p, loading_for_neighbor, false);
        }
        return;
    }

    // then issue our own self load (from token_in) if ready
    Message tk;
    // Start a new self-load only if none is currently active.
    if (NOW_VAL(p, self_load_active) || PMU_GET(p, off_chip_in_progress) || PMU_GET(p, off_chip_ready)) {
        return;
    }
    if (!fifo_peek(&p->ports.token_in, &tk)) return;
    if (tk.tag != MSG_TOKEN) return;

    TokID id = tk.tk.id;
    pmu_check_token_id(id, "token_in.id(peek)");
    // Only requirement to start: producer has installed first_entry for this token.
    if (!p->mems.first_valid[id]) return;

    if (fifo_take_tag(&p->ports.token_in, MSG_TOKEN, &tk)) {
        PMU_SET(p, input_token_st, tk.tk.st);
        // PMU_SET(p, self_load_dealloc_queued, false);
        printf(PMU_PREFIX "Processing token %d with stop token %d\n", PMU_COORDS(p), tk.tk.id, (uint32_t)tk.tk.st.st);
        // token already validated on peek
        TokID id = tk.tk.id;
        if (token_counter_is_free(&p->tc, id)) {
            // stale token id; ignore
            pmu_end_self_load_once(p);
            return;
        }
        WIRE_SET(p, self_load_active, true);
        WIRE_SET(p, self_load_token, tk.tk.id);
        StorageAddr loc = p->mems.first_entry[id];
        if (!coords_eq(&loc.coords, &p->coords) && loc.set != -1) {
            int dir = routing_direction(&p->coords, &loc.coords);
            pmu_check_dir(dir, "routing_direction(load->neighbor)");
            if (!fifo_empty(&p->ports.out_req_data[dir])) return; // can't enqueue yet
            printf(PMU_PREFIX "Load going to neighbor. Data_req_in_flight set to true, next_load_addr set to orig_token %d\n", PMU_COORDS(p), id);
            fifo_enq(&p->ports.out_req_data[dir], msg_load_req(p->coords, loc, tk.tk.deallocate, loc.coords, tk.tk.id));
            WIRE_SET(p, data_req_in_flight, true);
            PMU_SET(p, next_load_addr, ((LoadState) { .addr = loc, .deallocate = tk.tk.deallocate, .st = tk.tk.st, .orig_token = id, .requestor = p->coords }));
            return;
        } 
        if (loc.set == -1) {
            printf(PMU_PREFIX "Load going to OFF-CHIP (start_idx=%d)\n", PMU_COORDS(p), loc.frame);
            if (!PMU_GET(p, off_chip_in_progress) && !PMU_GET(p, off_chip_ready)) {
                // Serve off-chip stream starting at token's recorded frame index
                p->buf.next_unread = loc.frame;
                offchip_pipeline_read(p, &p->offchip_read_result, tk.tk.deallocate);
                WIRE_SET(p, off_chip_in_progress, true);
                PMU_SET(p, next_load_addr, ((LoadState) { .addr = loc, .deallocate = tk.tk.deallocate, .st = tk.tk.st, .orig_token = id, .requestor = p->coords }));
            }
            return;
        }
        pmu_check_onchip_addr(p, loc, "load(self)->mem_read(serve)");
        fifo_enq(&p->ports.out_mem_read, msg_mem_read(p->coords, MR_FromLoadServe, loc, tk.tk.deallocate, tk.tk.st, p->coords, id));
        printf(PMU_PREFIX "Issued enqueue for self load for set %d, frame %d\n", PMU_COORDS(p), loc.set, loc.frame);
        if (p->mems.next_valid[loc.set][loc.frame]) {
            printf(PMU_PREFIX "Initializing next load with orig_token %d\n", PMU_COORDS(p), id);
            StorageAddr n = loc.frame == FRPS-1 ? (pmu_check_onchip_addr(p, loc, "load(self):next_ptr(serve)"), p->mems.next_ptr[loc.set])
                                                : (StorageAddr){.coords = loc.coords, .set = loc.set, .frame = loc.frame + 1};
            PMU_SET(p, next_load_addr, ((LoadState) { .addr = n, .deallocate = tk.tk.deallocate, .st = tk.tk.st, .orig_token = id, .requestor = p->coords }));
        } else {
            printf(PMU_PREFIX "Load complete\n", PMU_COORDS(p));
            pmu_end_self_load_once(p);
        }
    }
}

static void ph_mem_read_response(PMU* p) { 
    Message m;
    if (fifo_peek(&p->ports.in_mem_read, &m)) {
        if (m.tag != MSG_MEM_READ) return; // only proceed if it's a mem read response
        if (m.mem_read.kind == MR_FromReq && fifo_full(&p->ports.noc_data_out)) return; // cannot send to neighbor if their fifo is full
        if ((m.mem_read.kind == MR_FromLoadSelf || m.mem_read.kind == MR_FromLoadServe) && fifo_full(&p->ports.data_out)) {printf("Data output is full"); return;} // cannot send to local data_out if full
    } 
    if (fifo_take_tag(&p->ports.in_mem_read, MSG_MEM_READ, &m)) {
        switch (m.mem_read.kind) {
            case MR_FromLoadServe: case MR_FromLoadSelf: {
                pmu_check_onchip_addr(p, m.mem_read.loc, "mem_read_response(load)->mem");
                TaggedTile tt = p->mems.mem[m.mem_read.loc.set][m.mem_read.loc.frame];
                // printf(PMU_PREFIX "Mem read response for load serve at cycle %d\n", PMU_COORDS(p), p->cycle);
                printf(PMU_PREFIX "LOADING from mem[set=%d][frame=%d], st=%d, tile[0:3]=%04x %04x %04x %04x\n", 
                       PMU_COORDS(p), m.mem_read.loc.set, m.mem_read.loc.frame, tt.st.st,
                       tt.t.word[0], tt.t.word[1], tt.t.word[2], tt.t.word[3]);
                if (!p->mems.next_valid[m.mem_read.loc.set][m.mem_read.loc.frame]) {
                    int out_rank = p->rank.st + m.mem_read.st.st;
                    tt.st = (StopToken) { out_rank };
                } 
                // printf(PMU_PREFIX "Emitting self loaded data with st = %d, at cycle %d\n", PMU_COORDS(p), ST_VAL(tt.st), p->cycle);
                printf(PMU_PREFIX "LOADING DATA from mem[set=%d][frame=%d]\n", PMU_COORDS(p), m.mem_read.loc.set, m.mem_read.loc.frame);
                fifo_enq(&p->ports.data_out, msg_data(p->coords, tt.t, tt.st));
                // If this is the tail of a self-served load and deallocate is requested,
                // enqueue exactly-one dealloc request here (after last beat hits data_out).
                // Tail completion for self-load: enqueue dealloc request exactly once AFTER last beat hits data_out.
                if (!p->mems.next_valid[m.mem_read.loc.set][m.mem_read.loc.frame]) {
                    if (m.mem_read.deallocate) {
                        TokID tid = PMU_GET(p, next_load_addr).orig_token;
                        pmu_request_self_dealloc(p, m.mem_read.token);
                    }
                    // pmu_end_self_load_once(p);
                }
                break;
            }
            case MR_FromReq: {
                pmu_check_onchip_addr(p, m.mem_read.loc, "mem_read_response(req)->mem");
                TaggedTile tt = p->mems.mem[m.mem_read.loc.set][m.mem_read.loc.frame];
                bool has_next = p->mems.next_valid[m.mem_read.loc.set][m.mem_read.loc.frame];
                printf(PMU_PREFIX "LOADING DATA from mem[set=%d][frame=%d] with has_next=%d\n", PMU_COORDS(p), m.mem_read.loc.set, m.mem_read.loc.frame, has_next);                
                StorageAddr next = m.mem_read.loc.frame == FRPS-1 ? p->mems.next_ptr[m.mem_read.loc.set] : (StorageAddr){.coords = m.mem_read.loc.coords, .set = m.mem_read.loc.set, .frame = m.mem_read.loc.frame + 1};
                DataWithNext dw = {.data = tt, .loc = m.mem_read.loc, .has_next = has_next, .next = next};
                printf(PMU_PREFIX "Mem read response for req load with has next=%d. Loc was (%d, %d), %d, %d\n", PMU_COORDS(p), has_next, m.mem_read.loc.coords.x, m.mem_read.loc.coords.y, m.mem_read.loc.set, m.mem_read.loc.frame);
                fifo_enq(&p->ports.noc_data_out, msg_load(p->coords, dw, m.mem_read.requestor));
                printf(PMU_PREFIX "Sent LOAD response with next set of %d\n", PMU_COORDS(p), dw.next.set);
                break;
            }
        }
    }
}

static void ph_recv_data_from_neighbor(PMU* p) {
    // consume LOAD replies sent to us, forward to neighbor or send to data_out and chain next request
    Message m;
    if (!fifo_peek(&p->ports.noc_data_in, &m)) return;
    if (m.tag != MSG_LOAD) return; // only proceed if it's a load response
    printf(PMU_PREFIX "Received load from noc data in\n", PMU_COORDS(p));
    if (fifo_full(&p->ports.data_out)) return;
    fifo_deq(&p->ports.noc_data_in, &m);
    
    if (!m.dw.has_next) {
        printf(PMU_PREFIX "No next to load, rank.st %d, next_load_addr st: %d\n", PMU_COORDS(p), p->rank.st, PMU_GET(p, next_load_addr).st.st);
        int out_rank = p->rank.st + PMU_GET(p, input_token_st).st;
        m.dw.data.st = (StopToken) { out_rank };
        // Completion of neighbor-served load: clear progress flags and deallocate originating token
        WIRE_SET(p, data_req_in_flight, false);
        printf(PMU_PREFIX "Setting data_req_in_flight to false\n", PMU_COORDS(p));
        TokID tid = PMU_GET(p, next_load_addr).orig_token;
        pmu_check_token_id(tid, "orig_token(neighbor completion)");
        // Request dealloc exactly once at final data_out beat.
        if (PMU_GET(p, next_load_addr).deallocate) {
            pmu_request_self_dealloc(p, tid);
        }
        // Token stream complete once tail beat is emitted.
        pmu_end_self_load_once(p);
    }
    if (!coords_eq(&m.dw.loc.coords, &m.dw.next.coords)) {
        WIRE_SET(p, data_req_in_flight, false);
    }
    printf(PMU_PREFIX "Has self_load_active %d and data_req_in_flight %d\n", PMU_COORDS(p), NOW_VAL(p, self_load_active), NOW_FLAG(p, data_req_in_flight));
    // Only advance next_load_addr when there is a next segment
    if (m.dw.has_next) {
        printf(PMU_PREFIX "Advancing next_load_addr to (%d, %d) set=%d frame=%d, orig_token=%d\n", PMU_COORDS(p), m.dw.next.coords.x, m.dw.next.coords.y, m.dw.next.set, m.dw.next.frame, PMU_GET(p, next_load_addr).orig_token);
        PMU_SET(p, next_load_addr, ((LoadState){.addr = m.dw.next, .deallocate = PMU_GET(p, next_load_addr).deallocate, .st = PMU_GET(p, next_load_addr).st, .orig_token = PMU_GET(p, next_load_addr).orig_token, .requestor = p->coords}));
    }
    // emit to local data_out
    printf(PMU_PREFIX "Emitting neighbor loaded data\n", PMU_COORDS(p));
    // printf(PMU_PREFIX "LOADING DATA from  at cycle %d\n", PMU_COORDS(p), p->cycle);
    fifo_enq(&p->ports.data_out, msg_data(p->coords, m.dw.data.t, m.dw.data.st));
    return;
}

static void ph_receive_update_pointer(PMU* p) {
    for (int d=0; d<DIRS; ++d) {
        Message m;
        if (!can_forward_message(p, &p->ports.in_upd[d], p->ports.out_upd)) {
            continue;
        }
        if (fifo_take_tag(&p->ports.in_upd[d], MSG_UPD_NEXT, &m)) {
            if (!coords_eq(&m.target, &p->coords)) { // forward the dealloc
                int dir = routing_direction(&p->coords, &m.target);
                fifo_enq(&p->ports.out_upd[dir], m);
            } else {
                pmu_stage_link(p, m.upd.prev, m.upd.next);
                printf(PMU_PREFIX "Received update pointer for next set %d\n", PMU_COORDS(p), m.upd.next.set);
                printf(PMU_PREFIX "Staging link between (%d, %d), %d, %d -> (%d, %d), %d, %d\n", PMU_COORDS(p), m.upd.prev.coords.x, m.upd.prev.coords.y, m.upd.prev.set, m.upd.prev.frame, m.upd.next.coords.x, m.upd.next.coords.y, m.upd.next.set, m.upd.next.frame);
            }
        }
    }
}

static void ph_set_phase(PMU* p) {
    // set next phase based on wires
    if (p->wires_valid.next_free) {
        PMU_SET(p, next_free, p->wires.next_free);
    }
    if (p->wires_valid.have_next_free) {
        PMU_SET(p, have_next_free, p->wires.have_next_free);
    }
    if (p->wires_valid.space_req_in_flight) {
        PMU_SET(p, space_req_in_flight, p->wires.space_req_in_flight);
    }
    if (p->wires_valid.num_space_reqs) {
        PMU_SET(p, num_space_reqs, p->wires.num_space_reqs);
    }
    if (p->wires_valid.data_req_in_flight) {
        PMU_SET(p, data_req_in_flight, p->wires.data_req_in_flight);
    }
    // if (p->wires_valid.off_chip_latency_counter) {
    //     PMU_SET(p, off_chip_latency_counter, p->wires.off_chip_latency_counter);
    // }
    if (p->wires_valid.off_chip_in_progress) {
        PMU_SET(p, off_chip_in_progress, p->wires.off_chip_in_progress);
    }
    if (p->wires_valid.self_load_active) {
        PMU_SET(p, self_load_active, p->wires.self_load_active);
    }
    if (p->wires_valid.self_load_token) {
        PMU_SET(p, self_load_token, p->wires.self_load_token);
    }
}

void pmu_tick_compute(PMU* p) {
    // === Your per-cycle order === THIS IS LOCKED IN, MATTERS FOR WIRING
    pmu_begin_tick(p);
    token_counter_begin_tick(&p->tc);
    ph_dealloc_walk(p);
    ph_mem_read_response(p);
    ph_receive_update_pointer(p);
    ph_recv_data_from_neighbor(p);
    ph_load_for_self_or_neighbor(p);
    ph_recv_space_request_and_respond(p);
    ph_receive_space_responses(p);
    ph_store_from_self_or_neighbor(p);
    ph_token_counter_service(p);
    ph_allocate_or_request_space(p);

    if (NOW_VAL(p, off_chip_latency_counter) > 0) {
        printf(PMU_PREFIX "Off-chip latency counter ticking down: %d -> %d\n", PMU_COORDS(p), NOW_VAL(p, off_chip_latency_counter), NOW_VAL(p, off_chip_latency_counter) - 1);
        PMU_SET(p, off_chip_latency_counter, NOW_VAL(p, off_chip_latency_counter) - 1);
        if (NOW_VAL(p, off_chip_latency_counter) <= 1) {
            PMU_SET(p, off_chip_ready, true);
            WIRE_SET(p, off_chip_in_progress, false);
        }
    }
    ph_set_phase(p);
}

static inline void pump(PMU* p, Fifo* src, Fifo* dst, const char* name) {
    Message m;
    while (!fifo_empty(src)) {
        if (fifo_full(dst)) {
            printf(PMU_PREFIX "Pump stalled: dst full. Full fifo name: %s\n", PMU_COORDS(p), name); // this does get triggered, but in current test case it's not slowing things down
            break;            // leave remaining for next commit
        }
        fifo_deq(src, &m);
        fifo_enq(dst, m);
    }
}

// Apply reg writes (only fields set this tick)
static inline void pmu_apply_regs(PMU* p){
    #define X(T,F) if (p->set.F##_set) p->cur.F = p->next.F;
    PMU_REG_FIELDS(X)
    #undef X
}

// Apply staged metadata pointer writes
static inline void pmu_apply_meta(PMU* p){
    for (int i=0;i<p->upd.n;++i){
        StorageAddr prev=p->upd.buf[i].prev, next=p->upd.buf[i].next;
        if (prev.set == -2) return;
        if (prev.set == -1) {
            offchip_upd_next(p, prev, next);
            printf(PMU_PREFIX "Called offchip_upd_next for staged link: prev=(%d, %d), %d, %d -> next=(%d, %d), %d, %d\n", PMU_COORDS(p), p->upd.buf[i].prev.coords.x, p->upd.buf[i].prev.coords.y, p->upd.buf[i].prev.set, p->upd.buf[i].prev.frame, p->upd.buf[i].next.coords.x, p->upd.buf[i].next.coords.y, p->upd.buf[i].next.set, p->upd.buf[i].next.frame);
        } else {
            pmu_check_onchip_addr(p, prev, "apply_meta(prev)");
            if (prev.set != next.set) {
                printf(PMU_PREFIX "Applying staged link: prev=(%d, %d), %d, %d -> next=(%d, %d), %d, %d\n", PMU_COORDS(p), p->upd.buf[i].prev.coords.x, p->upd.buf[i].prev.coords.y, p->upd.buf[i].prev.set, p->upd.buf[i].prev.frame, p->upd.buf[i].next.coords.x, p->upd.buf[i].next.coords.y, p->upd.buf[i].next.set, p->upd.buf[i].next.frame);
                p->mems.next_ptr[prev.set] = next;
            }
            p->mems.next_valid[prev.set][prev.frame] = true;
        }
    }
}

void pmu_tick_commit(PMU* p, PMU* nb[DIRS]) {
    for (int d=0; d<DIRS; ++d){
        PMU* q = nb[d]; if (!q) continue;
        int od = opposite_dir(d); if (od<0 || od>=DIRS) continue;
        pump(p, &p->ports.out_req_space[d], &q->ports.in_req_space[od], "space request");
        pump(p, &p->ports.out_req_data[d],  &q->ports.in_req_data[od], "data request");
        pump(p, &p->ports.out_rsp_space[d], &q->ports.in_rsp_space[od], "space response");
        pump(p, &p->ports.out_dealloc[d],   &q->ports.in_dealloc[od], "deallocation");
        pump(p, &p->ports.out_upd[d],       &q->ports.in_upd[od], "update");
    }
    pump(p, &p->ports.out_mem_read, &p->ports.in_mem_read, "mem read");
    // Apply all persistent writes *once*
    pmu_apply_meta(p);
    pmu_apply_regs(p);
    p->cycle++;
}
