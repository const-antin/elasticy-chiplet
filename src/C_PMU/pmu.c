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

// pmu_bogus_prev() is in pmu.h

static inline void pmu_end_self_load_once(PMU* p) {
    if (!p->set.self_load_active_set) WIRE_SET(p, self_load_active, false);
    if (!p->set.self_load_token_set)  WIRE_SET(p, self_load_token, (TokID)MAX_ENTRIES);
}

static inline void pmu_reset_set_metadata(PMU* p, uint16_t set) {
    for (int f = 0; f < FRPS; ++f) {
        p->mems.next_valid[set][f] = false;
    }
    p->mems.early_exit_frame[set] = -1;
}

void pmu_init(PMU* p, Coords c, StopToken rank, ArbitrationPolicy a, SpacePolicy s){
    memset(p, 0, sizeof(*p));
    memset(p->mems.early_exit_frame, -1, sizeof(p->mems.early_exit_frame));
    p->coords=c; p->rank=rank; p->arb=a; p->space=s;
    for (int d=0; d<DIRS; ++d){
        fifo_init(&p->ports.in_req_space[d]);  fifo_init(&p->ports.out_req_space[d]);
        fifo_init(&p->ports.in_rsp_space[d]);  fifo_init(&p->ports.out_rsp_space[d]);
        fifo_init(&p->ports.in_req_data[d]);   fifo_init(&p->ports.out_req_data[d]);
        fifo_init(&p->ports.in_dealloc[d]);    fifo_init(&p->ports.out_dealloc[d]);
        fifo_init(&p->ports.in_upd[d]);        fifo_init(&p->ports.out_upd[d]);
    }
    fifo_init(&p->ports.noc_data_in); fifo_init(&p->ports.noc_data_out);
    fifo_init(&p->ports.in_mem_read_self); fifo_init(&p->ports.out_mem_read_self);
    fifo_init(&p->ports.in_mem_read_nb); fifo_init(&p->ports.out_mem_read_nb);
    fifo_init(&p->ports.data_in); fifo_init(&p->ports.data_out);
    fifo_init(&p->ports.token_in); fifo_init(&p->ports.token_out);
    resume_fifo_init(p);
    deferred_dealloc_init(p);
    offchip_buffer_init(p);
    PMU_SET(p, off_chip_ready, false);
    PMU_SET(p, off_chip_in_progress, false);
    PMU_SET(p, dealloc_walk_active, false);
    PMU_SET(p, prev, pmu_bogus_prev());
    PMU_SET(p, self_load_active, false);
    PMU_SET(p, self_load_token, (TokID)MAX_ENTRIES);
    token_counter_init(&p->tc);

    // init internal token queues + stream builder
    tokres_init(&p->reserve_q);
    tokd_init(&p->dealloc_q);
    p->sb_first  = pmu_bogus_prev();
    p->store_tok_valid = false;
    p->store_tok = (TokID)MAX_ENTRIES;
    p->store_origin = c;
    p->store_origin_offset = 0;
    p->token_offset = 0;

    for (int sidx=0; sidx<SETS; ++sidx) {
        p->mems.set_free[sidx] = true;
        p->mems.set_used[sidx] = false;
    }
    p->cur.prev = (StorageAddr){0,0,p->coords};
}

static inline bool pmu_request_self_dealloc(PMU* p, TokID tid) {
#ifdef PMU_NO_DEALLOC
    (void)p; (void)tid; return true;
#else
    if (tokd_full(&p->dealloc_q)) return false;
    tokd_enq(&p->dealloc_q, tid);
    return true;
#endif
}

static inline bool pmu_request_dealloc(PMU* p, uint32_t global_tok) {
#ifdef PMU_NO_DEALLOC
    (void)p; (void)global_tok; return true;
#else
    TokID local_tok = global_to_local_tok(global_tok);
    if (is_local_token(p, global_tok)) {
        return pmu_request_self_dealloc(p, local_tok);
    }
    Coords origin = origin_coords_from_global_tok(global_tok);
    int dir = routing_direction(&p->coords, &origin);
    if (fifo_full(&p->ports.out_dealloc[dir])) return false;
    fifo_enq(&p->ports.out_dealloc[dir], msg_dealloc_token(p->coords, origin, local_tok));
    PMU_PRINTF(PMU_PREFIX "Remote dealloc: global_tok=%d local=%d -> origin (%d,%d)\n",
               PMU_COORDS(p), global_tok, local_tok, origin.x, origin.y);
    return true;
#endif
}


void deferred_dealloc_flush(PMU* p) {
    if (p->deferred_dealloc.n > 0) {
        int h = p->deferred_dealloc.h;
        uint32_t tok = p->deferred_dealloc.token[h];
        p->deferred_dealloc.h = (h + 1) % DEFERRED_DEALLOC_CAP;
        p->deferred_dealloc.n--;
        pmu_request_dealloc(p, tok);
    }
}

void pmu_begin_tick(PMU* p){
    memset(&p->next, 0, sizeof(p->next));
    memset(&p->set,  0, sizeof(p->set));
    memset(&p->wires,    0, sizeof(p->wires));
    memset(&p->wires_valid,  0, sizeof(p->wires_valid));
    p->mp = (MemReadPort){0};
    p->upd.n = 0;
    if (p->resume_fifo.n == 0 && p->deferred_dealloc.n > 0)
        deferred_dealloc_flush(p);
}

//
// Phase helpers: each reads ONLY inbox + state, enqueues to outboxes,
// and sets next-state flags. No neighbor’s inbox is touched directly.
//
static void ph_allocate_or_request_space(PMU* p) {
    if (!NOW_FLAG(p, have_next_free) && !NOW_FLAG(p, space_req_in_flight)) {
        uint16_t set;
        if (p->space.alloc_set(p->space.ctx, &set)) {
            PMU_PRINTF(PMU_PREFIX "Allocated set %d\n", PMU_COORDS(p), set);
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
        } else {
            // BFS_DEPTH=0: go directly to off-chip
            WIRE_SET(p, have_next_free, true);
            WIRE_SET(p, next_free, ((StorageAddr){-1, (int16_t)p->buf.next_free, p->coords}));
        }
    }
}

static void ph_receive_space_responses(PMU* p) {
    bool forwarding = PMU_GET(p, free_space_needs_resp);
    bool fwd_got_yes = PMU_GET(p, fwd_result_valid);
    StorageAddr fwd_addr = PMU_GET(p, fwd_result_addr);

    int num_resps = 0;
    for (int d=0; d<DIRS; ++d) {
        Message m;
        if (!fifo_empty(&p->ports.out_dealloc[d]) || (!fifo_take_tag(&p->ports.in_rsp_space[d], MSG_RSP_SPACE_YES, &m) &&
        !fifo_take_tag(&p->ports.in_rsp_space[d], MSG_RSP_SPACE_NO,  &m))) continue;
        num_resps++;
        if (m.tag == MSG_RSP_SPACE_YES) {
            if (forwarding && !fwd_got_yes) {
                fwd_got_yes = true;
                fwd_addr = (StorageAddr){m.loc.set, 0, m.loc.coords};
            } else if (!forwarding && !NOW_FLAG(p, have_next_free)) {
                WIRE_SET(p, have_next_free, true);
                WIRE_SET(p, next_free, ((StorageAddr){m.loc.set, 0, m.loc.coords}));
            } else {
                fifo_enq(&p->ports.out_dealloc[d], msg_dealloc(p->coords, m.loc, m.loc.coords));
            }
        }
    }
    if (num_resps > 0) {
        PMU_PRINTF(PMU_PREFIX "TRACE space_resp: got %d responses this tick (accumulated=%d, needed=%d, needs_fwd=%d)\n", PMU_COORDS(p), num_resps, PMU_GET(p, num_space_rsps), NOW_FLAG(p, num_space_reqs), forwarding);
    }
    if (PMU_GET(p, num_space_rsps) && PMU_GET(p, num_space_rsps) + num_resps >= NOW_FLAG(p, num_space_reqs)){
        PMU_PRINTF(PMU_PREFIX "TRACE space_resp: all responses in, have_next_free=%d, needs_fwd=%d\n", PMU_COORDS(p), NOW_FLAG(p, have_next_free), forwarding);
        WIRE_SET(p, space_req_in_flight, false);
        num_resps = 0;
        WIRE_SET(p, num_space_reqs, 0);
        if (forwarding) {
            PMU_SET(p, free_space_needs_resp, false);
            if (fwd_got_yes) {
                PMU_PRINTF(PMU_PREFIX "TRACE space_resp: forwarding YES (set=%d coords=(%d,%d))\n", PMU_COORDS(p), fwd_addr.set, fwd_addr.coords.x, fwd_addr.coords.y);
                fifo_enq(&p->ports.out_rsp_space[PMU_GET(p, free_space_response_dir)], msg_rsp_yes(p->coords, fwd_addr));
            } else {
                fifo_enq(&p->ports.out_rsp_space[PMU_GET(p, free_space_response_dir)], msg_rsp_no(p->coords));
            }
            PMU_SET(p, free_space_response_dir, DIR_NONE);
            fwd_got_yes = false;
        } else {
            if (!NOW_FLAG(p, have_next_free)) {
                PMU_PRINTF(PMU_PREFIX "OUT OF ON-CHIP SPACE, SETTING TO OFF CHIP (start_idx=%d)\n", PMU_COORDS(p), p->buf.next_free); PMU_FFLUSH(stdout);
                WIRE_SET(p, have_next_free, true);
                WIRE_SET(p, next_free, ((StorageAddr){-1, (int16_t)p->buf.next_free, p->coords}));
            } 
        }
    } else {
        num_resps += PMU_GET(p, num_space_rsps);
    }
    if (forwarding) {
        PMU_SET(p, fwd_result_valid, fwd_got_yes);
        PMU_SET(p, fwd_result_addr, fwd_addr);
    }
    PMU_SET(p, num_space_rsps, num_resps);
}

static void ph_token_counter_service(PMU* p) {
    // Only dealloc when BSV has consumed all pending output tiles.
    // Otherwise a pause can clear data_out, and re-load would hit freed sets.
    if (!tokd_empty(&p->dealloc_q) && p->resume_fifo.n == 0) {
        TokID tid = tokd_deq(&p->dealloc_q);
        pmu_check_token_id(tid, "dealloc_q.tid");
        if (!token_counter_is_free(&p->tc, tid)) {
            PMU_ASSERT(token_counter_deallocate(&p->tc, tid));
            p->mems.first_valid[tid] = false;
            pmu_enqueue_dealloc_walk(p, p->mems.first_entry[tid]);
            // PMU_PRINTF(PMU_PREFIX "Deallocated token %d from dealloc_q, enqueued dealloc walk\n", PMU_COORDS(p), tid);
        }
        return;
    }

    // Refill reserve tokens for STORE
    if (tokres_full(&p->reserve_q)) return;
    uint32_t new_tok;
    if (token_counter_allocate(&p->tc, &new_tok)) {
        // PMU_PRINTF(PMU_PREFIX "Allocated and enqueued new token %d for store\n", PMU_COORDS(p), new_tok);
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
        StorageAddr prev = PMU_GET(p, prev);
        bool continuing_cross_pmu = p->store_tok_valid && !coords_eq(&prev.coords, &p->coords) && prev.set != -2;
        if (idle_for_store && NOW_FLAG(p, have_next_free) && !coords_eq(&nf.coords, &p->coords) && !continuing_cross_pmu) {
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
        PMU_PRINTF("[PMU %d, %d] received non-DATA message on data_in. Msg is %d\n", p->coords.x, p->coords.y, m.tag);
        return;
    }
    int raw_st_dbg = m.data.st.st;
    StopEval se = processStopToken(m.data.st, p->rank);
    m.data.st = se.new_st;
    PMU_PRINTF(PMU_PREFIX "DBG-STORE-IN: raw_st=%d rank=%d -> new_st=%d emit=%d\n",
               PMU_COORDS(p), raw_st_dbg, p->rank.st, se.new_st.st, se.emit);
    if (se.emit && fifo_full(&p->ports.token_out)) {
        PMU_PRINTF(PMU_PREFIX "OUTPUT FULL, NOT STORING\n", PMU_COORDS(p));
        return;
    }

    // Start-of-stream: must have a reserved token ready.
    if (!p->store_tok_valid) {
        if (tokres_empty(&p->reserve_q)) {
            PMU_PRINTF(PMU_PREFIX "Cannot start stream: no reserved token\n", PMU_COORDS(p));
            return;
        }
        p->store_tok = tokres_deq(&p->reserve_q);
        p->store_tok_valid = true;
        p->sb_first = pmu_bogus_prev();
        p->store_origin = p->coords;
        p->store_origin_offset = p->token_offset;
    }
    
    StorageAddr prev = PMU_GET(p, prev);
    bool upd_neighbor_cond = !coords_eq(&prev.coords, &p->coords) && prev.set != -2;
    int prev_neigh_idx = routing_direction(&p->coords, &prev.coords);
    if (upd_neighbor_cond) pmu_check_dir(prev_neigh_idx, "prev_neigh_idx(store-self)");

    if (!NOW_FLAG(p, have_next_free)) {
        PMU_PRINTF(PMU_PREFIX "TRACE store: data_in has data but have_next_free=FALSE, can't store\n", PMU_COORDS(p));
        goto handle_neighbor_store;
    }
    {
        StorageAddr loc_preview = NOW_FLAG(p, next_free);
        bool dest_is_neighbor = !coords_eq(&loc_preview.coords, &p->coords);
        bool noc_blocked = dest_is_neighbor && fifo_full(&p->ports.noc_data_out);
        bool upd_blocked = upd_neighbor_cond && fifo_full(&p->ports.out_upd[prev_neigh_idx]);
        if (noc_blocked || upd_blocked || (upd_neighbor_cond && !fifo_empty(&p->ports.noc_data_out))) {
            goto handle_neighbor_store;
        }
    }
    if (NOW_FLAG(p, have_next_free)) {
        if (!fifo_take_tag(&p->ports.data_in, MSG_DATA, &m)) {
            goto handle_neighbor_store;
        }
        PMU_PRINTF(PMU_PREFIX "DBG-STORE-TAKE: fifo_take st=%d, overwriting with se.new_st=%d\n",
                   PMU_COORDS(p), m.data.st.st, se.new_st.st);
        m.data.st = se.new_st;
        StorageAddr loc = NOW_FLAG(p, next_free);
        int curr_neigh_idx = routing_direction(&p->coords, &loc.coords);
        if (!coords_eq(&loc.coords, &p->coords)) pmu_check_dir(curr_neigh_idx, "curr_neigh_idx(store-self)");
        if (!coords_eq(&loc.coords, &p->coords)) {
            PMU_PRINTF(PMU_PREFIX "SENT STORE DATA TO NEIGHBOR (%d,%d) for loc set=%d frame=%d\n", PMU_COORDS(p), loc.coords.x, loc.coords.y, loc.set, loc.frame);
            fifo_enq(&p->ports.noc_data_out, msg_store(p->coords, loc, (TaggedTile) { .t=m.data.t, .st=m.data.st }, loc.coords));
            p->stats.ctr_stores_neighbor++;
            p->busy_this_cycle = true;
        } else {
            if (loc.set == -1) {
                PMU_PRINTF(PMU_PREFIX "STORING DATA OFF-CHIP buf=%p, count@%p, next_free@%p, next_free=%d, count=%d\n", PMU_COORDS(p), (void*)&p->buf, (void*)&p->buf.count, (void*)&p->buf.next_free, p->buf.next_free, p->buf.count);
                offchip_store(p, (TaggedTile) { .t=m.data.t, .st=m.data.st });
                p->stats.ctr_stores_offchip++;
                p->busy_this_cycle = true;
            } else {
                pmu_check_onchip_addr(p, loc, "store(self)->mem");
                PMU_PRINTF(PMU_PREFIX "STORING DATA ON-CHIP to mem[set=%d][frame=%d], st=%d, tile[0:3]=%04x %04x %04x %04x\n", 
                       PMU_COORDS(p), loc.set, loc.frame, m.data.st.st,
                       m.data.t.word[0], m.data.t.word[1], m.data.t.word[2], m.data.t.word[3]);
                p->mems.mem[loc.set][loc.frame] = (TaggedTile) { .t=m.data.t, .st=m.data.st };
                p->mems.set_used[loc.set] = true;
                p->stats.ctr_stores_onchip++;
                p->busy_this_cycle = true;
            }
        }
        // Token assignment: allocate on first store in a chain; otherwise continue with current token
        TokID tok = p->store_tok;
        pmu_check_token_id(tok, "store_tok");
        if (p->store_tok_valid) {
            // Link locally when applicable
            if (prev.set != -2 && coords_eq(&prev.coords, &p->coords) && !storage_addr_eq(&loc, &prev)) {
                pmu_stage_link(p, prev, loc);
            } 
            if (upd_neighbor_cond) {
                fifo_enq(&p->ports.out_upd[prev_neigh_idx], msg_upd_next(p->coords, prev, loc, prev.coords));
            }
        }
        // Stream builder first element: set first_entry+first_valid immediately on origin
        if (p->sb_first.set == -2) {
            p->sb_first = loc;
            if (coords_eq(&p->store_origin, &p->coords)) {
                p->mems.first_entry[tok] = loc;
                p->mems.first_valid[tok] = true;
            }
        }

        // If this element emits (final of stream), set prev to a sentinel
        if (se.emit) {
            PMU_SET(p, prev, pmu_bogus_prev());
            uint32_t global_tok = tok + p->store_origin_offset;
            if (coords_eq(&p->store_origin, &p->coords)) {
                p->mems.first_entry[tok] = p->sb_first;
            }
            fifo_enq(&p->ports.token_out, msg_token(p->coords, global_tok, true, se.new_st));
            p->stats.ctr_tokens_emitted++;

            // reset builder/token
            p->sb_first = pmu_bogus_prev();
            p->store_tok_valid = false;
            p->store_tok = (TokID)MAX_ENTRIES;    
            PMU_PRINTF(PMU_PREFIX "DBG-TOKEN-OUT: tok=%d global=%d new_st=%d (raw_st was %d)\n", PMU_COORDS(p), tok, global_tok, se.new_st.st, raw_st_dbg);
            PMU_PRINTF(PMU_PREFIX "Emitting token %d (global %d)\n", PMU_COORDS(p), tok, global_tok);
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
            if (!fifo_empty(&p->ports.noc_data_in)) {
                Message peek_m;
                fifo_peek(&p->ports.noc_data_in, &peek_m);
                PMU_PRINTF(PMU_PREFIX "TRACE store: noc_data_in not empty but head is tag=%d (not MSG_STORE)\n", PMU_COORDS(p), peek_m.tag);
            }
            return;
        }

        StorageAddr loc=n.dw.loc;
        PMU_PRINTF(PMU_PREFIX "STORING DATA FOR NEIGHBOR at loc %d,%d\n", PMU_COORDS(p), loc.set, loc.frame);
        p->mems.mem[loc.set][loc.frame] = n.dw.data;
        p->mems.set_used[loc.set] = true;
        p->stats.ctr_stores_for_neighbor++;
        p->busy_this_cycle = true;
        if (loc.frame>0) {
            StorageAddr prev=(StorageAddr){loc.set,(uint16_t)(loc.frame-1),loc.coords};
            pmu_stage_link(p, prev, loc);
            // PMU_PRINTF(PMU_PREFIX "Staging link neighbors between (%d, %d), %d, %d -> (%d, %d), %d, %d\n", PMU_COORDS(p), prev.coords.x, prev.coords.y, prev.set, prev.frame, loc.coords.x, loc.coords.y, loc.set, loc.frame);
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

        if (fifo_take_tag(&p->ports.in_dealloc[d], MSG_DEALLOC_TOKEN, &m)) {
            if (!coords_eq(&m.target, &p->coords)) {
                int dir = routing_direction(&p->coords, &m.target);
                if (!fifo_full(&p->ports.out_dealloc[dir])) fifo_enq(&p->ports.out_dealloc[dir], m);
                return;
            }
            TokID ltok = m.tk.id;
            pmu_check_token_id(ltok, "MSG_DEALLOC_TOKEN");
            PMU_PRINTF(PMU_PREFIX "Remote dealloc received: local_tok=%d from (%d,%d)\n",
                       PMU_COORDS(p), ltok, m.origin.x, m.origin.y);
            pmu_request_self_dealloc(p, ltok);
            return;
        }

        if (fifo_take_tag(&p->ports.in_dealloc[d], MSG_DEALLOC, &m)) {
            if (!coords_eq(&m.target, &p->coords)) {
                int dir = routing_direction(&p->coords, &m.target);
                if (!fifo_full(&p->ports.out_dealloc[dir])) fifo_enq(&p->ports.out_dealloc[dir], m);
                return;
            }
            StorageAddr a = m.loc;
            if (!p->mems.set_used[a.set]) {
                PMU_PRINTF(PMU_PREFIX "MSG_DEALLOC: SKIP set %d (already freed/not owned)\n", PMU_COORDS(p), a.set);
                return;
            }
            p->space.free_set(p->space.ctx, a.set);
            p->mems.set_used[a.set] = false;
            pmu_reset_set_metadata(p, a.set);
            p->stats.ctr_sets_freed++;
            PMU_PRINTF(PMU_PREFIX "MSG_DEALLOC: freed set %d (from (%d,%d))\n", PMU_COORDS(p), a.set, m.origin.x, m.origin.y);
            return;
        }

        // dealloc walk finished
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

        // requesting to start dealloc walk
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
                if (!p->mems.set_used[cur.set]) {
                    PMU_PRINTF(PMU_PREFIX "Dealloc-walk: SKIP set %d (already freed/not owned)\n", PMU_COORDS(p), cur.set);
                    has_next = false;
                    break;
                }
                StorageAddr candidate = p->mems.next_ptr[cur.set];
                for (int f = 0; f < FRPS; ++f) {
                    if (!p->mems.next_valid[cur.set][f]) {
                        has_next = false;
                        break;
                    }
                }
                p->space.free_set(p->space.ctx, cur.set);
                p->mems.set_used[cur.set] = false;
                pmu_reset_set_metadata(p, cur.set);
                p->stats.ctr_sets_freed++;
                PMU_PRINTF(PMU_PREFIX "Dealloc-walk: freed set %d\n", PMU_COORDS(p), cur.set);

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
        // PMU_PRINTF(PMU_PREFIX "Deallocation walk active\n", PMU_COORDS(p));
        StorageAddr a = addr;

        if ((int)a.set == -1) {
            if (a.frame >= 0 && a.frame < BUFFER_SIZE && p->buf.next_valid[a.frame]) {
                StorageAddr next_seg = p->buf.next_ptr[a.frame];
                p->buf.next_valid[a.frame] = false;
                if (p->buf.count > 0) p->buf.count--;
                addr = next_seg;
            } else {
                active = false;
            }
        } else if (!coords_eq(&a.coords, &p->coords)) {
            int dir = routing_direction(&p->coords, &a.coords);
            if (!fifo_full(&p->ports.out_dealloc[dir])) {
                fifo_enq(&p->ports.out_dealloc[dir], msg_dealloc_walk_req(p->coords, a, a.coords));
            }
        } else if (!p->mems.set_used[a.set]) {
            PMU_PRINTF(PMU_PREFIX "Dealloc-walk: SKIP local set %d (already freed/not owned)\n", PMU_COORDS(p), a.set);
            active = false;
        } else {
            StorageAddr next = p->mems.next_ptr[a.set];
            bool has_next = true;
            for (int f = 0; f < FRPS; ++f) {
                if (!p->mems.next_valid[a.set][f]) {
                    has_next = false;
                    break;
                }
            }
            p->space.free_set(p->space.ctx, a.set);
            p->mems.set_used[a.set] = false;
            pmu_reset_set_metadata(p, a.set);
            p->stats.ctr_sets_freed++;
            PMU_PRINTF(PMU_PREFIX "Deallocated set %d\n", PMU_COORDS(p), a.set);

            if (!has_next) {
                active = false;
            } else {
                addr = next;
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
    // handle ongoing load requests first
    if (NOW_VAL(p, self_load_active) && !PMU_GET(p, data_req_in_flight)) {
        PMU_PRINTF(PMU_PREFIX "Load in progress was true, continuing load with next set %d, frame %d coords=(%d,%d) local=%d\n", PMU_COORDS(p), PMU_GET(p, next_load_addr.addr.set), PMU_GET(p, next_load_addr.addr.frame), PMU_GET(p, next_load_addr.addr.coords.x), PMU_GET(p, next_load_addr.addr.coords.y), coords_eq(&PMU_GET(p, next_load_addr.addr.coords), &p->coords));
        StorageAddr loc = PMU_GET(p, next_load_addr).addr;
        bool deallocate = PMU_GET(p, next_load_addr).deallocate;
        StopToken st = PMU_GET(p, next_load_addr).st;
        if (pmu_is_sentinel_addr(loc)) {
            int dir = routing_direction(&p->coords, &loc.coords);
            if (dir == DIR_NONE) {
                TokID ltok = global_to_local_tok(PMU_GET(p, next_load_addr).orig_token);
                if (p->mems.first_valid[ltok]) {
                    StorageAddr real = p->mems.first_entry[ltok];
                    PMU_PRINTF(PMU_PREFIX "Sentinel re-resolve: token %d -> set=%d frame=%d coords=(%d,%d)\n",
                               PMU_COORDS(p), ltok, real.set, real.frame, real.coords.x, real.coords.y);
                    PMU_SET(p, next_load_addr, ((LoadState){ .addr = real, .deallocate = deallocate, .st = st,
                        .orig_token = PMU_GET(p, next_load_addr).orig_token, .requestor = p->coords }));
                } else {
                    PMU_PRINTF(PMU_PREFIX "Sentinel re-resolve: token %d first_valid=false, ending load\n", PMU_COORDS(p), ltok);
                    pmu_end_self_load_once(p);
                }
            } else {
                if (!fifo_empty(&p->ports.out_req_data[dir])) goto end_of_ongoing_loads;
                p->load_epoch++;
                PMU_PRINTF(PMU_PREFIX "Sentinel re-send: foreign load to (%d,%d) epoch=%d\n",
                           PMU_COORDS(p), loc.coords.x, loc.coords.y, p->load_epoch);
                fifo_enq(&p->ports.out_req_data[dir], msg_load_req(p->coords, loc, deallocate, loc.coords,
                    global_to_local_tok(PMU_GET(p, next_load_addr).orig_token), p->load_epoch));
                WIRE_SET(p, data_req_in_flight, true);
            }
            goto end_of_ongoing_loads;
        }
        if (!coords_eq(&loc.coords, &p->coords) && !PMU_GET(p, off_chip_in_progress) && !PMU_GET(p, off_chip_ready)) {
            if (!fifo_empty(&p->ports.out_req_data[routing_direction(&p->coords, &loc.coords)])) goto end_of_ongoing_loads;
            p->load_epoch++;
            PMU_PRINTF(PMU_PREFIX "Load going to neighbor (%d, %d) set=%d frame=%d epoch=%d\n", PMU_COORDS(p), loc.coords.x, loc.coords.y, loc.set, loc.frame, p->load_epoch);
            fifo_enq(&p->ports.out_req_data[routing_direction(&p->coords, &loc.coords)], msg_load_req(p->coords, loc, deallocate, loc.coords, PMU_GET(p, next_load_addr).orig_token, p->load_epoch));
            WIRE_SET(p, data_req_in_flight, true);
            return;
        }
        if (loc.set == -1 || PMU_GET(p, off_chip_in_progress) || PMU_GET(p, off_chip_ready)) {
            if (!PMU_GET(p, off_chip_in_progress) && !PMU_GET(p, off_chip_ready)) {
                PMU_PRINTF(PMU_PREFIX "OFF CHIP Starting new load\n", PMU_COORDS(p));
                if (loc.set == -1) p->buf.next_unread = loc.frame;
                offchip_pipeline_read(p, &p->offchip_read_result, deallocate);
                p->off_chip_load_epoch = p->load_epoch;
                WIRE_SET(p, off_chip_in_progress, true);
            } else if (PMU_GET(p, off_chip_ready) && p->off_chip_load_epoch < p->load_epoch) {
                PMU_PRINTF(PMU_PREFIX "OFF CHIP DISCARD: stale epoch %d < current %d, discarding entire off-chip load\n",
                           PMU_COORDS(p), p->off_chip_load_epoch, p->load_epoch);
                PMU_SET(p, off_chip_ready, false);
                PMU_SET(p, off_chip_load_num_read, 0);
                pmu_end_self_load_once(p);
                goto end_of_ongoing_loads;
            } else if (PMU_GET(p, off_chip_ready) && !fifo_full(&p->ports.data_out)) {
                if (PMU_GET(p, off_chip_load_num_read) < PMU_GET(p, off_chip_load_num_total)) {
                    PMU_PRINTF(PMU_PREFIX "LOADING DATA off-chip read result for load %d\n", PMU_COORDS(p), PMU_GET(p, off_chip_load_num_read));
                    PMU_BOUNDS_CHECK_I((int)PMU_GET(p, off_chip_load_num_read), NUM_OFF_CHIP_PIPELINED, "offchip_read_result index");
                    int rd = PMU_GET(p, off_chip_load_num_read);
                    StopToken out_st = p->offchip_read_result.out[rd].st;
                    if (!p->offchip_read_result.next_valid[rd]) {
                        int oc_out = p->rank.st + PMU_GET(p, input_token_st).st;
                        PMU_PRINTF(PMU_PREFIX "DBG-OFFCHIP-TAIL: rd=%d stored_st=%d rank=%d token_st=%d -> out_st=%d\n",
                                   PMU_COORDS(p), rd, out_st.st, p->rank.st, PMU_GET(p, input_token_st).st, oc_out);
                        out_st = (StopToken) { oc_out };
                    }
                    fifo_enq(&p->ports.data_out, msg_data(p->coords, p->offchip_read_result.out[rd].t, out_st));
                    resume_fifo_push(p, loc, PMU_GET(p, next_load_addr).orig_token);
                    p->stats.ctr_loads_offchip++;
                    p->busy_this_cycle = true;
                    if (p->offchip_read_result.next_valid[rd]) {
                        PMU_PRINTF(PMU_PREFIX "OFF CHIP Initializing next load of loc (%d, %d) %d %d with orig_token %d\n", PMU_COORDS(p), p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].coords.x, p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].coords.y, p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].set, p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].frame, PMU_GET(p, next_load_addr).orig_token);
                        PMU_SET(p, next_load_addr, ((LoadState) { .addr = p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)], .deallocate = deallocate, .st = st, .orig_token = PMU_GET(p, next_load_addr).orig_token, .requestor = p->coords }));
                    } else {
                        uint32_t gtok = PMU_GET(p, next_load_addr).orig_token;
                        PMU_PRINTF(PMU_PREFIX "OFF CHIP load complete, dealloc global_tok %d\n", PMU_COORDS(p), gtok);
                        if (deallocate) deferred_dealloc_push(p, gtok);
                        pmu_end_self_load_once(p);
                    }
                    if (PMU_GET(p, off_chip_load_num_read) == PMU_GET(p, off_chip_load_num_total) - 1) {
                        PMU_SET(p, off_chip_ready, false);
                        PMU_SET(p, off_chip_load_num_read, 0);
                        PMU_PRINTF(PMU_PREFIX "Off-chip load complete\n", PMU_COORDS(p));
                    } else {
                        PMU_SET(p, off_chip_load_num_read, PMU_GET(p, off_chip_load_num_read) + 1);
                    }
                }
            } 
            goto end_of_ongoing_loads;
        }
        if (fifo_full(&p->ports.out_mem_read_self)) goto end_of_ongoing_loads;
        pmu_check_onchip_addr(p, loc, "load(self):next_valid");
        fifo_enq(&p->ports.out_mem_read_self, msg_mem_read(p->coords, MR_FromLoadSelf, loc, deallocate, st, p->coords, PMU_GET(p, next_load_addr).orig_token, p->load_epoch));
        resume_fifo_push(p, loc, PMU_GET(p, next_load_addr).orig_token);
        pmu_check_onchip_addr(p, loc, "load(self):next_ptr");
        StorageAddr n = next_addr_in_chain(p, loc);
        PMU_SET(p, next_load_addr, ((LoadState){.addr = n, .deallocate = deallocate, .st = PMU_GET(p, next_load_addr).st, .orig_token = PMU_GET(p, next_load_addr).orig_token, .requestor = p->coords}));
        pmu_check_onchip_addr(p, loc, "load(self)->mem_read");
        if (is_chain_tail(p, loc)) {
            // Tail reached: do not issue another mem_read for a non-existent next frame
            PMU_PRINTF(PMU_PREFIX "Load complete\n", PMU_COORDS(p));
            pmu_end_self_load_once(p);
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
    uint8_t original_requestor_epoch = 0;
    if (PMU_GET(p, loading_for_neighbor)) {
        PMU_PRINTF(PMU_PREFIX "TRACE load_fn: continuing neighbor serve\n", PMU_COORDS(p));
        hasLoadForNeighbor = true;
        loc = PMU_GET(p, next_load_for_neighbor).addr;
        deallocate = PMU_GET(p, next_load_for_neighbor).deallocate;
        original_requestor = PMU_GET(p, next_load_for_neighbor).requestor;
        original_requestor_token = PMU_GET(p, next_load_for_neighbor).orig_token;
        original_requestor_epoch = PMU_GET(p, next_load_for_neighbor).load_epoch;
    } else {
        for (int i=0;i<DIRS;++i) {
            int d=(PMU_GET(p, rr_reqdata)+i)%DIRS;
            Message m;
            if (!can_forward_message(p, &p->ports.in_req_data[d], p->ports.out_req_data)) {
                continue;
            }
            if (fifo_peek(&p->ports.in_req_data[d], &m) && m.tag == MSG_REQ_LOAD
                && (coords_eq(&m.req.loc.coords, &p->coords) || pmu_is_sentinel_addr(m.req.loc))
                && fifo_full(&p->ports.out_mem_read_nb)) {
                PMU_SET(p, rr_reqdata, (d + 1) % DIRS);
                break;
            }
            if (fifo_take_tag(&p->ports.in_req_data[d], MSG_REQ_LOAD, &m)) {
                if (pmu_is_sentinel_addr(m.req.loc) && coords_eq(&m.req.loc.coords, &p->coords)) {
                    TokID ltok = m.req.token;
                    pmu_check_token_id(ltok, "sentinel MSG_REQ_LOAD token");
                    if (!p->mems.first_valid[ltok]) {
                        PMU_PRINTF(PMU_PREFIX "Sentinel resolve: token %d has first_valid=false (stale foreign load after migration), dropping\n",
                                   PMU_COORDS(p), ltok);
                        PMU_SET(p, rr_reqdata, (d + 1) % DIRS);
                        break;
                    }
                    loc = p->mems.first_entry[ltok];
                    deallocate = m.req.deallocate;
                    hasLoadForNeighbor = true;
                    original_requestor = m.origin;
                    original_requestor_token = ltok;
                    original_requestor_epoch = m.load_epoch;
                    PMU_PRINTF(PMU_PREFIX "Sentinel resolve: token %d -> first_entry set=%d frame=%d coords=(%d,%d)\n",
                               PMU_COORDS(p), ltok, loc.set, loc.frame, loc.coords.x, loc.coords.y);
                } else if (!coords_eq(&m.req.loc.coords, &p->coords)) {
                    int dir = routing_direction(&p->coords, &m.req.loc.coords);
                    fifo_enq(&p->ports.out_req_data[dir], m);
                } else {
                    loc = m.req.loc;
                    deallocate = m.req.deallocate;
                    hasLoadForNeighbor = true;
                    original_requestor = m.origin;
                    original_requestor_token = m.req.token;
                    original_requestor_epoch = m.load_epoch;
                }
            }
            PMU_SET(p, rr_reqdata, (d + 1) % DIRS);
            break;
        }
    }
    if (hasLoadForNeighbor && !fifo_full(&p->ports.out_mem_read_nb)) {
        if (!pmu_is_offchip_addr(loc) && coords_eq(&loc.coords, &p->coords)) pmu_check_onchip_addr(p, loc, "load(neighbor)->mem_read");
        PMU_PRINTF(PMU_PREFIX "TRACE load_fn: serving neighbor request set=%d frame=%d for requestor (%d,%d) epoch=%d\n", PMU_COORDS(p), loc.set, loc.frame, original_requestor.x, original_requestor.y, original_requestor_epoch);
        fifo_enq(&p->ports.out_mem_read_nb, msg_mem_read(p->coords, MR_FromReq, loc, deallocate, (StopToken) {0}, original_requestor, original_requestor_token, original_requestor_epoch));

        bool more_local = false;
        if (pmu_is_offchip_addr(loc)) {
            int buf_idx = loc.frame;
            if (buf_idx >= 0 && buf_idx < BUFFER_SIZE && p->buf.next_valid[buf_idx]) {
                StorageAddr next_oc = p->buf.next_ptr[buf_idx];
                if (coords_eq(&next_oc.coords, &p->coords)) {
                    more_local = true;
                    PMU_SET(p, loading_for_neighbor, true);
                    PMU_SET(p, next_load_for_neighbor, ((LoadState) { .addr = next_oc, .deallocate = deallocate, .st = {0}, .orig_token = original_requestor_token, .requestor = original_requestor, .load_epoch = original_requestor_epoch }));
                    PMU_PRINTF(PMU_PREFIX "TRACE load_fn: more offchip neighbor frames, next set=%d frame=%d\n", PMU_COORDS(p), next_oc.set, next_oc.frame);
                }
            }
        } else {
            StorageAddr next = next_addr_in_chain(p, loc);
            if (loc.frame < FRPS - 1 && !is_chain_tail(p, loc) && coords_eq(&next.coords, &p->coords)) {
                more_local = true;
                PMU_SET(p, loading_for_neighbor, true);
                PMU_PRINTF(PMU_PREFIX "TRACE load_fn: more neighbor frames to serve, next=(%d,%d) set=%d frame=%d\n", PMU_COORDS(p), next.coords.x, next.coords.y, next.set, next.frame);
                PMU_SET(p, next_load_for_neighbor, ((LoadState) { .addr = next, .deallocate = deallocate, .st = {0}, .orig_token = original_requestor_token, .requestor = original_requestor, .load_epoch = original_requestor_epoch }));
            }
        }
        if (!more_local) {
            PMU_SET(p, loading_for_neighbor, false);
            PMU_PRINTF(PMU_PREFIX "TRACE load_fn: done serving neighbor set (frame=%d)\n", PMU_COORDS(p), loc.frame);
        }
        return;
    }

    // then issue our own self load (from token_in) if ready
    Message tk;
    // Start a new self-load only if none is currently active.
    if (NOW_VAL(p, self_load_active) || PMU_GET(p, off_chip_in_progress) || PMU_GET(p, off_chip_ready)) {
        PMU_PRINTF(PMU_PREFIX "TRACE load_fn: self_load blocked (active=%d offchip_ip=%d offchip_rdy=%d)\n", PMU_COORDS(p), NOW_VAL(p, self_load_active), PMU_GET(p, off_chip_in_progress), PMU_GET(p, off_chip_ready));
        return;
    }
    if (!fifo_peek(&p->ports.token_in, &tk)) {
        PMU_PRINTF(PMU_PREFIX "TRACE load_fn: no token in token_in\n", PMU_COORDS(p));
        return;
    }
    if (tk.tag != MSG_TOKEN) {
        PMU_PRINTF(PMU_PREFIX "TRACE load_fn: token_in head is not MSG_TOKEN (tag=%d)\n", PMU_COORDS(p), tk.tag);
        return;
    }

    uint32_t global_tok = tk.tk.id;
    bool is_foreign = !is_local_token(p, global_tok);
    TokID id = global_to_local_tok(global_tok);

    if (is_foreign) {
        Coords origin = origin_coords_from_global_tok(global_tok);
        int dir = routing_direction(&p->coords, &origin);
        pmu_check_dir(dir, "routing_direction(load->foreign_origin)");
        if (fifo_full(&p->ports.out_req_data[dir])) {
            PMU_PRINTF(PMU_PREFIX "TRACE load_fn: foreign token %d blocked (out_req_data full)\n", PMU_COORDS(p), global_tok);
            return;
        }
    } else {
        pmu_check_token_id(id, "token_in.id(peek)");
        if (!p->mems.first_valid[id]) {
            PMU_PRINTF(PMU_PREFIX "TRACE load_fn: token %d not yet stored (first_valid=false)\n", PMU_COORDS(p), id);
            return;
        }
        StorageAddr peek_loc = p->mems.first_entry[id];
        if (coords_eq(&peek_loc.coords, &p->coords) && peek_loc.set != -1
            && fifo_full(&p->ports.out_mem_read_self)) {
            return;
        }
    }

    if (fifo_take_tag(&p->ports.token_in, MSG_TOKEN, &tk)) {
        global_tok = tk.tk.id;
        is_foreign = !is_local_token(p, global_tok);
        id = global_to_local_tok(global_tok);
        PMU_SET(p, input_token_st, tk.tk.st);
        PMU_PRINTF(PMU_PREFIX "Processing token: global=%d local=%d foreign=%d st=%d deallocate=%d\n", PMU_COORDS(p), global_tok, id, is_foreign, (uint32_t)tk.tk.st.st, tk.tk.deallocate);

        if (is_foreign) {
            Coords origin = origin_coords_from_global_tok(global_tok);
            StorageAddr sentinel = { .set = -3, .frame = 0, .coords = origin };
            int dir = routing_direction(&p->coords, &origin);
            pmu_check_dir(dir, "routing_direction(load->foreign_origin)");
            WIRE_SET(p, self_load_active, true);
            WIRE_SET(p, self_load_token, global_tok);
            p->load_epoch++;
            fifo_enq(&p->ports.out_req_data[dir], msg_load_req(p->coords, sentinel, tk.tk.deallocate, origin, id, p->load_epoch));
            WIRE_SET(p, data_req_in_flight, true);
            PMU_SET(p, next_load_addr, ((LoadState) { .addr = sentinel, .deallocate = tk.tk.deallocate, .st = tk.tk.st, .orig_token = global_tok, .requestor = p->coords }));
            PMU_PRINTF(PMU_PREFIX "Foreign token %d -> sentinel MSG_REQ_LOAD to origin (%d,%d) epoch=%d\n", PMU_COORDS(p), global_tok, origin.x, origin.y, p->load_epoch);
            return;
        }

        if (token_counter_is_free(&p->tc, id)) {
            pmu_end_self_load_once(p);
            return;
        }
        WIRE_SET(p, self_load_active, true);
        WIRE_SET(p, self_load_token, global_tok);
        StorageAddr loc = p->mems.first_entry[id];
        if (!coords_eq(&loc.coords, &p->coords) && loc.set != -1) {
            int dir = routing_direction(&p->coords, &loc.coords);
            pmu_check_dir(dir, "routing_direction(load->neighbor)");
            if (!fifo_empty(&p->ports.out_req_data[dir])) return;
            p->load_epoch++;
            PMU_PRINTF(PMU_PREFIX "Load going to neighbor. Data_req_in_flight set to true, orig_token %d (global %d) epoch=%d\n", PMU_COORDS(p), id, global_tok, p->load_epoch);
            fifo_enq(&p->ports.out_req_data[dir], msg_load_req(p->coords, loc, tk.tk.deallocate, loc.coords, id, p->load_epoch));
            WIRE_SET(p, data_req_in_flight, true);
            PMU_SET(p, next_load_addr, ((LoadState) { .addr = loc, .deallocate = tk.tk.deallocate, .st = tk.tk.st, .orig_token = global_tok, .requestor = p->coords }));
            return;
        } 
        if (loc.set == -1) {
            PMU_PRINTF(PMU_PREFIX "Load going to OFF-CHIP (start_idx=%d)\n", PMU_COORDS(p), loc.frame);
            if (!PMU_GET(p, off_chip_in_progress) && !PMU_GET(p, off_chip_ready)) {
                p->buf.next_unread = loc.frame;
                offchip_pipeline_read(p, &p->offchip_read_result, tk.tk.deallocate);
                p->off_chip_load_epoch = p->load_epoch;
                WIRE_SET(p, off_chip_in_progress, true);
                PMU_SET(p, next_load_addr, ((LoadState) { .addr = loc, .deallocate = tk.tk.deallocate, .st = tk.tk.st, .orig_token = global_tok, .requestor = p->coords }));
            }
            return;
        }
        pmu_check_onchip_addr(p, loc, "load(self)->mem_read(serve)");
        fifo_enq(&p->ports.out_mem_read_self, msg_mem_read(p->coords, MR_FromLoadServe, loc, tk.tk.deallocate, tk.tk.st, p->coords, global_tok, p->load_epoch));
        resume_fifo_push(p, loc, global_tok);
        PMU_PRINTF(PMU_PREFIX "Issued enqueue for self load for set %d, frame %d\n", PMU_COORDS(p), loc.set, loc.frame);
        if (!is_chain_tail(p, loc)) {
            PMU_PRINTF(PMU_PREFIX "Initializing next load with orig_token %d (global %d)\n", PMU_COORDS(p), id, global_tok);
            pmu_check_onchip_addr(p, loc, "load(self):next_ptr(serve)");
            StorageAddr n = next_addr_in_chain(p, loc);
            PMU_SET(p, next_load_addr, ((LoadState) { .addr = n, .deallocate = tk.tk.deallocate, .st = tk.tk.st, .orig_token = global_tok, .requestor = p->coords }));
        } else {
            PMU_PRINTF(PMU_PREFIX "Load complete\n", PMU_COORDS(p));
            pmu_end_self_load_once(p);
        }
    }
}

static void ph_mem_read_response(PMU* p) { 
    Message m;

    // Neighbor-serve reads (MR_FromReq) -> noc_data_out
    if (fifo_peek(&p->ports.in_mem_read_nb, &m) && m.tag == MSG_MEM_READ) {
        if (fifo_full(&p->ports.noc_data_out)) {
            PMU_PRINTF(PMU_PREFIX "TRACE mem_read_resp: MR_FromReq BLOCKED (noc_data_out full)\n", PMU_COORDS(p));
        } else {
            fifo_take_tag(&p->ports.in_mem_read_nb, MSG_MEM_READ, &m);
            TaggedTile tt;
            bool has_next;
            StorageAddr next;
            if (pmu_is_offchip_addr(m.mem_read.loc)) {
                int buf_idx = m.mem_read.loc.frame;
                PMU_BOUNDS_CHECK(buf_idx >= 0 && buf_idx < BUFFER_SIZE, "offchip nb-serve buf_idx=%d", buf_idx);
                tt = p->buf.data[buf_idx];
                has_next = p->buf.next_valid[buf_idx];
                next = has_next ? p->buf.next_ptr[buf_idx] : m.mem_read.loc;
                PMU_PRINTF(PMU_PREFIX "DBG-NB-SERVE-OFFCHIP: buf_idx=%d stored_st=%d has_next=%d\n",
                           PMU_COORDS(p), buf_idx, tt.st.st, has_next);
            } else {
                pmu_check_onchip_addr(p, m.mem_read.loc, "mem_read_response(req)->mem");
                tt = p->mems.mem[m.mem_read.loc.set][m.mem_read.loc.frame];
                has_next = !is_chain_tail(p, m.mem_read.loc);
                next = next_addr_in_chain(p, m.mem_read.loc);
                PMU_PRINTF(PMU_PREFIX "DBG-NB-SERVE: set=%d fr=%d stored_st=%d has_next=%d\n",
                           PMU_COORDS(p), m.mem_read.loc.set, m.mem_read.loc.frame, tt.st.st, has_next);
            }
            DataWithNext dw = {.data = tt, .loc = m.mem_read.loc, .has_next = has_next, .next = next};
            PMU_PRINTF(PMU_PREFIX "TRACE mem_read_resp: MR_FromReq sending MSG_LOAD to (%d,%d) epoch=%d\n", PMU_COORDS(p), m.mem_read.requestor.x, m.mem_read.requestor.y, m.load_epoch);
            fifo_enq(&p->ports.noc_data_out, msg_load(p->coords, dw, m.mem_read.requestor, m.load_epoch));
            p->stats.ctr_loads_served_neighbor++;
            p->busy_this_cycle = true;
            PMU_PRINTF(PMU_PREFIX "Sent LOAD response with next set of %d\n", PMU_COORDS(p), dw.next.set);
        }
    }

    // Self-load reads (MR_FromLoadSelf / MR_FromLoadServe) → data_out
    if (fifo_peek(&p->ports.in_mem_read_self, &m) && m.tag == MSG_MEM_READ) {
        if (fifo_full(&p->ports.data_out)) {
            PMU_PRINTF(PMU_PREFIX "TRACE mem_read_resp: MR_FromLoad BLOCKED (data_out full), kind=%d\n", PMU_COORDS(p), m.mem_read.kind);
        } else {
            fifo_take_tag(&p->ports.in_mem_read_self, MSG_MEM_READ, &m);
            pmu_check_onchip_addr(p, m.mem_read.loc, "mem_read_response(load)->mem");
            TaggedTile tt = p->mems.mem[m.mem_read.loc.set][m.mem_read.loc.frame];
            int stored_st_dbg = tt.st.st;
            if (is_chain_tail(p, m.mem_read.loc)) {
                int out_rank = p->rank.st + m.mem_read.st.st;
                PMU_PRINTF(PMU_PREFIX "DBG-SELFLOAD-TAIL: set=%d fr=%d stored_st=%d rank=%d token_st=%d -> out_st=%d\n",
                           PMU_COORDS(p), m.mem_read.loc.set, m.mem_read.loc.frame, stored_st_dbg, p->rank.st, m.mem_read.st.st, out_rank);
                tt.st = (StopToken) { out_rank };
            } else {
                PMU_PRINTF(PMU_PREFIX "DBG-SELFLOAD-MID: set=%d fr=%d stored_st=%d -> out_st=%d\n",
                           PMU_COORDS(p), m.mem_read.loc.set, m.mem_read.loc.frame, stored_st_dbg, tt.st.st);
            }
            PMU_PRINTF(PMU_PREFIX "LOADING DATA from mem[set=%d][frame=%d]\n", PMU_COORDS(p), m.mem_read.loc.set, m.mem_read.loc.frame);
            fifo_enq(&p->ports.data_out, msg_data(p->coords, tt.t, tt.st));
            p->stats.ctr_loads_onchip++;
            p->busy_this_cycle = true;
            if (is_chain_tail(p, m.mem_read.loc) && m.mem_read.deallocate) {
                deferred_dealloc_push(p, m.mem_read.token);
            }
        }
    }
}

static void ph_recv_data_from_neighbor(PMU* p) {
    if (p->nb_load_buf.complete) {
        PMU_PRINTF(PMU_PREFIX "TRACE nb_recv: skipped (buffer complete, count=%d drain=%d)\n", PMU_COORDS(p), p->nb_load_buf.count, p->nb_load_buf.drain_idx);
        return;
    }
    Message m;
    if (!fifo_peek(&p->ports.noc_data_in, &m)) return;
    if (m.tag != MSG_LOAD) {
        PMU_PRINTF(PMU_PREFIX "TRACE nb_recv: noc_data_in head is tag=%d (not MSG_LOAD)\n", PMU_COORDS(p), m.tag);
        return;
    }

    if (m.load_epoch != p->load_epoch) {
        fifo_deq(&p->ports.noc_data_in, &m);
        PMU_PRINTF(PMU_PREFIX "TRACE nb_recv: DISCARDING stale MSG_LOAD (epoch %d != current %d)\n", PMU_COORDS(p), m.load_epoch, p->load_epoch);
        return;
    }

    if (p->nb_load_buf.count >= FRPS) {
        PMU_PRINTF(PMU_PREFIX "TRACE nb_recv: buffer full (count=%d >= FRPS=%d)\n", PMU_COORDS(p), p->nb_load_buf.count, FRPS);
        return;
    }

    fifo_deq(&p->ports.noc_data_in, &m);
    p->nb_load_buf.frames[p->nb_load_buf.count] = m.dw;
    p->nb_load_buf.count++;
    PMU_PRINTF(PMU_PREFIX "TRACE nb_recv: buffered frame set=%d fr=%d has_next=%d (buf count=%d)\n", PMU_COORDS(p), m.dw.loc.set, m.dw.loc.frame, m.dw.has_next, p->nb_load_buf.count);

    if (!m.dw.has_next || m.dw.loc.frame == FRPS - 1 || p->nb_load_buf.count >= FRPS) {
        p->nb_load_buf.complete = true;
        PMU_PRINTF(PMU_PREFIX "TRACE nb_recv: buffer marked COMPLETE\n", PMU_COORDS(p));
    }
}

static void ph_drain_neighbor_load_buffer(PMU* p) {
    if (p->nb_load_buf.drain_idx >= p->nb_load_buf.count) return;
    if (!NOW_VAL(p, self_load_active)) {
        p->nb_load_buf.count = 0;
        p->nb_load_buf.drain_idx = 0;
        p->nb_load_buf.complete = false;
        return;
    }

    if (fifo_full(&p->ports.data_out)) {
        PMU_PRINTF(PMU_PREFIX "TRACE nb_drain: BLOCKED data_out full (drain=%d count=%d complete=%d)\n", PMU_COORDS(p), p->nb_load_buf.drain_idx, p->nb_load_buf.count, p->nb_load_buf.complete);
        return;
    }

    DataWithNext frame = p->nb_load_buf.frames[p->nb_load_buf.drain_idx];

    if (!frame.has_next) {
        int out_rank = p->rank.st + PMU_GET(p, input_token_st).st;
        PMU_PRINTF(PMU_PREFIX "DBG-NB-DRAIN-END: stored_st=%d rank=%d token_st=%d -> out_st=%d\n",
                   PMU_COORDS(p), frame.data.st.st, p->rank.st, PMU_GET(p, input_token_st).st, out_rank);
        frame.data.st = (StopToken) { out_rank };
        WIRE_SET(p, data_req_in_flight, false);
        uint32_t gtok = PMU_GET(p, next_load_addr).orig_token;
        if (PMU_GET(p, next_load_addr).deallocate) {
            deferred_dealloc_push(p, gtok);
        }
        pmu_end_self_load_once(p);
    }
    if (frame.has_next) {
        PMU_SET(p, next_load_addr, ((LoadState){.addr = frame.next, .deallocate = PMU_GET(p, next_load_addr).deallocate, .st = PMU_GET(p, next_load_addr).st, .orig_token = PMU_GET(p, next_load_addr).orig_token, .requestor = p->coords, .load_epoch = p->load_epoch}));
    }

    fifo_enq(&p->ports.data_out, msg_data(p->coords, frame.data.t, frame.data.st));
    resume_fifo_push(p, frame.loc, PMU_GET(p, next_load_addr).orig_token);
    p->stats.ctr_loads_neighbor++;
    p->busy_this_cycle = true;
    PMU_PRINTF(PMU_PREFIX "Drained neighbor load buffer frame %d\n", PMU_COORDS(p), p->nb_load_buf.drain_idx);
    p->nb_load_buf.drain_idx++;

    if (p->nb_load_buf.drain_idx >= p->nb_load_buf.count && p->nb_load_buf.complete) {
        DataWithNext last = p->nb_load_buf.frames[p->nb_load_buf.count - 1];
        p->nb_load_buf.count = 0;
        p->nb_load_buf.drain_idx = 0;
        p->nb_load_buf.complete = false;
        if (last.has_next) {
            PMU_PRINTF(PMU_PREFIX "TRACE nb_drain: buffer reset, more data expected → clearing data_req_in_flight for re-request\n", PMU_COORDS(p));
            WIRE_SET(p, data_req_in_flight, false);
        } else {
            PMU_PRINTF(PMU_PREFIX "TRACE nb_drain: buffer reset (complete)\n", PMU_COORDS(p));
        }
    }
}

static void ph_receive_update_pointer(PMU* p) {
    for (int d=0; d<DIRS; ++d) {
        Message m;
        if (!can_forward_message(p, &p->ports.in_upd[d], p->ports.out_upd)) {
            continue;
        }
        if (fifo_take_tag(&p->ports.in_upd[d], MSG_UPD_NEXT, &m)) {
            if (!coords_eq(&m.target, &p->coords)) {
                int dir = routing_direction(&p->coords, &m.target);
                fifo_enq(&p->ports.out_upd[dir], m);
            } else {
                pmu_stage_link(p, m.upd.prev, m.upd.next);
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
    p->busy_this_cycle = false;
    p->stats.ctr_total_cycles++;
    PMU_PRINTF(PMU_PREFIX "TICK %d | self_load=%d data_req_flight=%d loading_nb=%d | din=%d data_out=%d noc_out=%d noc_in=%d mr_s=%d/%d mr_n=%d/%d | nbbuf(cnt=%d drain=%d comp=%d) | have_free=%d\n",
        PMU_COORDS(p), p->cycle,
        NOW_VAL(p, self_load_active), PMU_GET(p, data_req_in_flight), PMU_GET(p, loading_for_neighbor),
        p->ports.data_in.n, p->ports.data_out.n, p->ports.noc_data_out.n, p->ports.noc_data_in.n,
        p->ports.in_mem_read_self.n, p->ports.out_mem_read_self.n,
        p->ports.in_mem_read_nb.n, p->ports.out_mem_read_nb.n,
        p->nb_load_buf.count, p->nb_load_buf.drain_idx, p->nb_load_buf.complete,
        NOW_FLAG(p, have_next_free));
    token_counter_begin_tick(&p->tc);
    ph_dealloc_walk(p);
    ph_receive_update_pointer(p);
    ph_mem_read_response(p);
    ph_recv_data_from_neighbor(p);
    ph_drain_neighbor_load_buffer(p);
    ph_load_for_self_or_neighbor(p);
    ph_recv_space_request_and_respond(p);
    ph_receive_space_responses(p);
    ph_store_from_self_or_neighbor(p);
    ph_token_counter_service(p);
    ph_allocate_or_request_space(p);

    if (NOW_VAL(p, off_chip_latency_counter) > 0) {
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
            PMU_PRINTF(PMU_PREFIX "Pump stalled: dst full. Full fifo name: %s\n", PMU_COORDS(p), name); // this does get triggered, but in current test case it's not slowing things down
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
        if (prev.set == -2) continue;
        if (prev.set == -1) {
            offchip_upd_next(p, prev, next);
            PMU_PRINTF(PMU_PREFIX "Called offchip_upd_next for staged link: prev=(%d, %d), %d, %d -> next=(%d, %d), %d, %d\n", PMU_COORDS(p), p->upd.buf[i].prev.coords.x, p->upd.buf[i].prev.coords.y, p->upd.buf[i].prev.set, p->upd.buf[i].prev.frame, p->upd.buf[i].next.coords.x, p->upd.buf[i].next.coords.y, p->upd.buf[i].next.set, p->upd.buf[i].next.frame);
        } else {
            pmu_check_onchip_addr(p, prev, "apply_meta(prev)");
            bool cross_set = (prev.set != next.set) ||
                             !coords_eq(&prev.coords, &next.coords);
            if (cross_set) {
                if (p->mems.next_valid[prev.set][FRPS-1] &&
                    !storage_addr_eq(&p->mems.next_ptr[prev.set], &next)) {
                    PMU_PRINTF(PMU_PREFIX "CHAIN OVERWRITE: set %d next_ptr was (%d,%d) s=%d f=%d, now (%d,%d) s=%d f=%d (prev.frame=%d)\n",
                        PMU_COORDS(p), prev.set,
                        p->mems.next_ptr[prev.set].coords.x, p->mems.next_ptr[prev.set].coords.y,
                        p->mems.next_ptr[prev.set].set, p->mems.next_ptr[prev.set].frame,
                        next.coords.x, next.coords.y, next.set, next.frame, prev.frame);
                }
                p->mems.next_ptr[prev.set] = next;
                if (prev.frame < FRPS - 1)
                    p->mems.early_exit_frame[prev.set] = (int8_t)prev.frame;
            }
            p->mems.next_valid[prev.set][prev.frame] = true;
        }
    }
}

void pmu_tick_commit(PMU* p, TransitLink transit_out[DIRS]) {
    for (int d=0; d<DIRS; ++d){
        if (!p->mems.has_nb[d]) continue;
        pump(p, &p->ports.out_req_space[d], &transit_out[d].req_space, "space request");
        pump(p, &p->ports.out_req_data[d],  &transit_out[d].req_data,  "data request");
        pump(p, &p->ports.out_rsp_space[d], &transit_out[d].rsp_space, "space response");
        pump(p, &p->ports.out_dealloc[d],   &transit_out[d].dealloc,   "deallocation");
        pump(p, &p->ports.out_upd[d],       &transit_out[d].upd,       "update");
    }
    pump(p, &p->ports.out_mem_read_self, &p->ports.in_mem_read_self, "mem read self");
    pump(p, &p->ports.out_mem_read_nb, &p->ports.in_mem_read_nb, "mem read nb");
    pmu_apply_meta(p);
    pmu_apply_regs(p);
    if (p->busy_this_cycle) p->stats.ctr_busy_cycles++;
    p->cycle++;
}

void pmu_display_stats(PMU* p) {
    PMUStats* s = &p->stats;
    uint32_t total_stores = s->ctr_stores_onchip + s->ctr_stores_offchip + s->ctr_stores_neighbor;
    uint32_t total_loads  = s->ctr_loads_onchip  + s->ctr_loads_offchip  + s->ctr_loads_neighbor;
    uint32_t total_accesses = total_stores + total_loads;
    uint32_t capacity = SETS * FRPS;

    printf("+----------------------------------------------------------\n");
    printf("| PMU [%d, %d]  (%u tiles on-chip capacity)\n", p->coords.x, p->coords.y, capacity);
    printf("+----------------------------------------------------------\n");

    printf("| Writes:      %6u  (on-chip: %u, off-chip: %u, neighbor: %u)\n",
           total_stores, s->ctr_stores_onchip, s->ctr_stores_offchip, s->ctr_stores_neighbor);
    if (total_stores > 0)
        printf("|   On-chip rate: %u%%\n", s->ctr_stores_onchip * 100 / total_stores);

    printf("| Reads:       %6u  (on-chip: %u, off-chip: %u, neighbor: %u)\n",
           total_loads, s->ctr_loads_onchip, s->ctr_loads_offchip, s->ctr_loads_neighbor);
    if (total_loads > 0)
        printf("|   On-chip rate: %u%%\n", s->ctr_loads_onchip * 100 / total_loads);

    if (total_accesses > 0)
        printf("| Overall on-chip rate: %u%%\n",
               (s->ctr_stores_onchip + s->ctr_loads_onchip) * 100 / total_accesses);

    printf("| Stored for neighbor: %6u\n", s->ctr_stores_for_neighbor);
    printf("| Served neighbor loads: %4u\n", s->ctr_loads_served_neighbor);
    printf("| Tokens emitted: %10u\n", s->ctr_tokens_emitted);
    printf("| Sets freed:     %10u\n", s->ctr_sets_freed);

    printf("| Off-chip: %u reads (%u tiles), %u tiles written\n",
           s->ctr_offchip_reads, s->ctr_offchip_tiles_read, s->ctr_offchip_tiles_written);

    printf("| Cycles:      %6u total, %u busy (%u%% utilization)\n",
           s->ctr_total_cycles, s->ctr_busy_cycles,
           s->ctr_total_cycles > 0 ? s->ctr_busy_cycles * 100 / s->ctr_total_cycles : 0);

    if (total_accesses > 0)
        printf("| Avg cycles/access: %u\n", s->ctr_total_cycles / total_accesses);

    printf("+----------------------------------------------------------\n");
}
