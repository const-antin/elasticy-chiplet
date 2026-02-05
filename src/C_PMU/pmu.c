// pmu.c (core idea) ------------------------------------------
#include "pmu.h"
#include <string.h>
#include "off_chip.h"

uint32_t fifo_epoch = 0;

typedef struct { StopToken new_st; bool emit; } StopEval;
static inline StopEval processStopToken(StopToken st, StopToken rank) {
    if (st.st >= rank.st) return (StopEval) { (StopToken) { st.st - rank.st }, true };
    return (StopEval) { (StopToken) { st.st }, false };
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
    PMU_SET(p, next_free_token, 1);

    for (int sidx=0; sidx<SETS; ++sidx) p->mems.set_free[sidx]=true;
    p->cur.prev = (StorageAddr){0,0,p->coords};
    // RR cursors default 0; other regs default 0/false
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
            // printf("[PMU %d, %d] received first space response yes\n", p->coords.x, p->coords.y);
            WIRE_SET(p, have_next_free, true);
            WIRE_SET(p, next_free, ((StorageAddr){m.loc.set, 0, m.loc.coords}));
        } else if (m.tag==MSG_RSP_SPACE_YES) {
            // printf("[PMU %d, %d] received extra space response yes, returning dealloc\n", p->coords.x, p->coords.y);
            // extra YES → return dealloc to sender
            fifo_enq(&p->ports.out_dealloc[d], msg_dealloc(p->coords, m.loc, m.origin));
        } else {
            // printf("[PMU %d, %d] received space response no\n", p->coords.x, p->coords.y);
        }
    }
    if (PMU_GET(p, num_space_rsps) && PMU_GET(p, num_space_rsps) + num_resps >= NOW_FLAG(p, num_space_reqs)){
        WIRE_SET(p, space_req_in_flight, false);
        num_resps = 0;
        WIRE_SET(p, num_space_reqs, 0);
        if (PMU_GET(p, free_space_needs_resp)) { // needs to forward response
            // printf("[PMU %d, %d] forwarding space\n", p->coords.x, p->coords.y);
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
                printf("[PMU %d, %d] OUT OF ON-CHIP SPACE, SETTING TO OFF CHIP\n", p->coords.x, p->coords.y); fflush(stdout);
                WIRE_SET(p, have_next_free, true);
                WIRE_SET(p, next_free, ((StorageAddr){-1, 0, p->coords})); // set of -1 means off-chip
            } 
        }
    } else {
        num_resps += PMU_GET(p, num_space_rsps);
    }
    PMU_SET(p, num_space_rsps, num_resps);
}

static void ph_store_from_self_or_neighbor(PMU* p) {
    // Priority: local data in first, then neighbor STORE messages (FIFO order per dir)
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
        printf(PMU_PREFIX "OUTPUT FULL, NOT STORING cycle %d\n", PMU_COORDS(p), p->cycle);
        return;
    }
    
    bool upd_neighbor_cond = !coords_eq(&PMU_GET(p, prev).coords, &p->coords) && PMU_GET(p, prev).frame == FRPS - 1;
    int prev_neigh_idx = routing_direction(&p->coords, &PMU_GET(p, prev).coords);
    if (upd_neighbor_cond) pmu_check_dir(prev_neigh_idx, "prev_neigh_idx(store-self)");
    if (NOW_FLAG(p, have_next_free) && (!upd_neighbor_cond || fifo_empty(&p->ports.noc_data_out)) && fifo_take_tag(&p->ports.data_in, MSG_DATA, &m)) {
        printf(PMU_PREFIX "handling STORE from self (st=%d) at cycle %d\n", PMU_COORDS(p), m.data.st.st, p->cycle);
        StorageAddr loc = NOW_FLAG(p, next_free);
        // actually do the store (to self or neighbor)
        int curr_neigh_idx = routing_direction(&p->coords, &loc.coords);
        if (!coords_eq(&loc.coords, &p->coords)) pmu_check_dir(curr_neigh_idx, "curr_neigh_idx(store-self)");
        if (!coords_eq(&loc.coords, &p->coords) && fifo_full(&p->ports.noc_data_out)) {printf("didn't actually store"); return;} // cannot send to neighbor if their fifo is full
        if (!coords_eq(&loc.coords, &p->coords)) {
            printf(PMU_PREFIX "SENT STORE DATA TO NEIGHBOR %d, %d for loc %d, %d, with upd_neighbor_cond: %d at cycle %d\n", PMU_COORDS(p), loc.coords.x, loc.coords.y, loc.set, loc.frame, upd_neighbor_cond, p->cycle);
            fifo_enq(&p->ports.noc_data_out, msg_store(p->coords, loc, (TaggedTile) { .t=m.data.t, .st=m.data.st }, loc.coords));
        } else {
            printf(PMU_PREFIX "STORING DATA at loc %d,%d cycle %d\n", PMU_COORDS(p), loc.set, loc.frame, p->cycle);
            if (loc.set == -1) {
                printf(PMU_PREFIX "STORING OFF-CHIP DATA at cycle %d\n", PMU_COORDS(p), p->cycle);
                offchip_store(p, (TaggedTile) { .t=m.data.t, .st=m.data.st });
            } else {
                pmu_check_onchip_addr(p, loc, "store(self)->mem");
                printf(PMU_PREFIX "STORING to mem[set=%d][frame=%d], st=%d, tile[0:3]=%04x %04x %04x %04x\n", 
                       PMU_COORDS(p), loc.set, loc.frame, m.data.st.st,
                       m.data.t.word[0], m.data.t.word[1], m.data.t.word[2], m.data.t.word[3]);
                p->mems.mem[loc.set][loc.frame] = (TaggedTile) { .t=m.data.t, .st=m.data.st };
            }
        }
        // NOTE: Avoid double-writing token_counter in one tick.
        // The "first_valid" assignment and the "emit token => increment" both
        // want to update token_counter, so we compute the effective token once
        // and do at most one PMU_SET(token_counter, ...).
        TokID tok = (TokID)PMU_GET(p, token_counter);
        pmu_check_token_id(tok, "token_counter(first_valid)");
        bool assigned_new_tok = false;
        if (!p->mems.first_valid[tok]) {
            TokID nf = (TokID)PMU_GET(p, next_free_token);
            pmu_check_token_id(nf, "next_free_token(assign)");
            tok = nf;
            assigned_new_tok = true;
            PMU_SET(p, next_free_token, (uint32_t)(nf + 1));
            p->mems.first_valid[tok] = true;
            p->mems.first_entry[tok] = loc;
        } else {
            if (coords_eq(&PMU_GET(p, prev).coords, &p->coords) && !storage_addr_eq(&loc, &PMU_GET(p, prev))) {
                printf(PMU_PREFIX "Staging link local between (%d, %d), %d, %d -> (%d, %d), %d, %d at cycle %d\n", PMU_COORDS(p), PMU_GET(p, prev).coords.x, PMU_GET(p, prev).coords.y, PMU_GET(p, prev).set, PMU_GET(p, prev).frame, loc.coords.x, loc.coords.y, loc.set, loc.frame, p->cycle);
                pmu_stage_link(p, PMU_GET(p, prev), loc);
            } 
            if (upd_neighbor_cond) {
                printf(PMU_PREFIX "UPDATING LINK at neighbor (%d, %d) for prev loc: %d,%d to new loc (%d, %d) %d,%d at cycle %d\n", 
                       PMU_COORDS(p), PMU_GET(p, prev).coords.x, PMU_GET(p, prev).coords.y, PMU_GET(p, prev).set, PMU_GET(p, prev).frame, loc.coords.x, loc.coords.y, loc.set, loc.frame, p->cycle);
                fifo_enq(&p->ports.out_upd[prev_neigh_idx], msg_upd_next(p->coords, PMU_GET(p, prev), loc, PMU_GET(p, prev).coords));
            }
        }
        PMU_SET(p, prev, loc);
        if (se.emit) {
            printf(PMU_PREFIX "Emitting token %d at cycle %d\n", PMU_COORDS(p), tok, p->cycle);
            fflush(stdout);
            fifo_enq(&p->ports.token_out, msg_token(p->coords, tok, true, se.new_st));
            PMU_SET(p, token_counter, (uint32_t)(tok + 1));
        } else if (assigned_new_tok) {
            // Commit the newly assigned token counter even if we didn't emit yet.
            PMU_SET(p, token_counter, (uint32_t)tok);
        }
        // advance frame or release set
        bool full = ((loc.frame+1)>=FRPS || se.emit);
        if (full) { WIRE_SET(p, have_next_free, false); } else { StorageAddr nf = loc; nf.frame++; WIRE_SET(p, next_free, nf); }
        return;
    }

handle_neighbor_store:
    {
        // 2) neighbor STORE
        printf(PMU_PREFIX "Reached handle_neighbor_store in pmu.c\n", PMU_COORDS(p));
        Message n;
        if (!fifo_take_tag(&p->ports.noc_data_in, MSG_STORE, &n)) {
            if (!fifo_empty(&p->ports.noc_data_in)) {
                Message peeked;
                fifo_peek(&p->ports.noc_data_in, &peeked);
                printf(PMU_PREFIX "Next message in noc_data_in is not STORE, it's tag %d at cycle %d\n", PMU_COORDS(p), peeked.tag, p->cycle);
            }
            return;
        }

        printf(PMU_PREFIX "handling STORE from neighbor %d (st=%d) at cycle %d\n", PMU_COORDS(p), n.dw.data.st.st, p->cycle);

        StorageAddr loc=n.dw.loc;
        printf(PMU_PREFIX "STORING DATA at loc %d,%d cycle %d\n", PMU_COORDS(p), loc.set, loc.frame, p->cycle);
        p->mems.mem[loc.set][loc.frame] = n.dw.data; // (optionally, stage write)
        // Link update (local) - not necessary because we don't store next pointers within a set
        if (loc.frame>0) {
            StorageAddr prev=(StorageAddr){loc.set,(uint16_t)(loc.frame-1),loc.coords};
            // StorageAddr loc=(StorageAddr){loc.set,(uint16_t)(loc.frame), prev.coords};
            pmu_stage_link(p, prev, loc);
            printf("Staging link neighbors between (%d, %d), %d, %d -> (%d, %d), %d, %d at cycle %d\n", PMU_COORDS(p), prev.coords.x, prev.coords.y, prev.set, prev.frame, loc.coords.x, loc.coords.y, loc.set, loc.frame, p->cycle);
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

static void ph_receive_dealloc(PMU* p) {
    for (int i=0; i<DIRS; ++i) {
        int d = (PMU_GET(p, rr_dealloc) + i) % DIRS;
        Message m;
        if (!can_forward_message(p, &p->ports.in_dealloc[d], p->ports.out_dealloc)) {
            continue;
        }
        if (fifo_take_tag(&p->ports.in_dealloc[d], MSG_DEALLOC, &m)) {
            if (!coords_eq(&m.loc.coords, &p->coords)) { // forward the dealloc
                int dir = routing_direction(&p->coords, &m.loc.coords);
                fifo_enq(&p->ports.out_dealloc[dir], m);
            } else {
                p->space.free_set(p->space.ctx, m.loc.set);
                PMU_SET(p, rr_dealloc, (d + 1) % DIRS);
                return;
            }
        }
    }
}

static void ph_load_for_self_or_neighbor(PMU* p) {
    if (!fifo_empty(&p->ports.out_mem_read)) {printf(PMU_PREFIX "out mem read is full at cycle %d\n", PMU_COORDS(p), p->cycle); return;} // don't respond if there's no way to issue a memory read
    // handle ongoing load requests first
    if (PMU_GET(p, load_in_progress) && !PMU_GET(p, data_req_in_flight)) {
        printf(PMU_PREFIX "Load in progress was true, continuing load with next set %d at cycle %d\n", PMU_COORDS(p), PMU_GET(p, next_load_addr.addr.set), p->cycle);
        StorageAddr loc = PMU_GET(p, next_load_addr).addr;
        bool deallocate = PMU_GET(p, next_load_addr).deallocate;
        StopToken st = PMU_GET(p, next_load_addr).st;
        if (!coords_eq(&loc.coords, &p->coords)) {
            printf(PMU_PREFIX "Load going to neighbor (%d, %d) at cycle %d\n", PMU_COORDS(p), loc.coords.x, loc.coords.y, p->cycle);
            if (!fifo_empty(&p->ports.out_req_data[routing_direction(&p->coords, &loc.coords)])) goto end_of_ongoing_loads; // can't enqueue yet
            fifo_enq(&p->ports.out_req_data[routing_direction(&p->coords, &loc.coords)], msg_load_req(p->coords, loc, deallocate, loc.coords));
            WIRE_SET(p, data_req_in_flight, true);
            return;
        }
        if (loc.set == -1) {
            // printf(PMU_PREFIX "Load going to OFF-CHIP at cycle %d\n", PMU_COORDS(p), p->cycle);
            if (!PMU_GET(p, off_chip_in_progress) && !PMU_GET(p, off_chip_ready)) {
                printf(PMU_PREFIX "OFF CHIP Starting new load at cycle %d\n", PMU_COORDS(p), p->cycle);
                offchip_pipeline_read(p, &p->offchip_read_result, deallocate);
                PMU_SET(p, off_chip_in_progress, true);
            } else if (PMU_GET(p, off_chip_ready) && !fifo_full(&p->ports.data_out)) {
                // If off-chip is ready, we can process the read result
                printf(PMU_PREFIX "Processing off-chip read result at cycle %d\n", PMU_COORDS(p), p->cycle);
                if (PMU_GET(p, off_chip_load_num_read) < PMU_GET(p, off_chip_load_num_total)) {
                    printf(PMU_PREFIX "Off-chip read result valid at index %d\n", PMU_COORDS(p), PMU_GET(p, off_chip_load_num_read));
                    PMU_SET(p, off_chip_load_num_read, PMU_GET(p, off_chip_load_num_read) + 1);
                    if (PMU_GET(p, off_chip_load_num_read) == PMU_GET(p, off_chip_load_num_total) - 1) {
                        PMU_SET(p, off_chip_ready, false);
                        printf(PMU_PREFIX "Off-chip load complete at cycle %d\n", PMU_COORDS(p), p->cycle);
                    }
                    printf(PMU_PREFIX "LOADING DATA off-chip read result for load %d at cycle %d\n", PMU_COORDS(p), PMU_GET(p, off_chip_load_num_read), p->cycle);
                    PMU_BOUNDS_CHECK_I((int)PMU_GET(p, off_chip_load_num_read), NUM_OFF_CHIP_PIPELINED, "offchip_read_result index");
                    fifo_enq(&p->ports.data_out, msg_data(p->coords, p->offchip_read_result.out[PMU_GET(p, off_chip_load_num_read)].t, p->offchip_read_result.out[PMU_GET(p, off_chip_load_num_read)].st));
                    if (p->offchip_read_result.next_valid[PMU_GET(p, off_chip_load_num_read)]) {
                        printf(PMU_PREFIX "OFF CHIP Initializing next load of loc (%d, %d) %d %d at cycle %d\n", PMU_COORDS(p), p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].coords.x, p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].coords.y, p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].set, p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)].frame, p->cycle);
                        PMU_SET(p, load_in_progress, true);
                        PMU_SET(p, next_load_addr, ((LoadState) { .addr = p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)], .deallocate = deallocate, .st = st, .orig_token = PMU_GET(p, next_load_addr).orig_token, .requestor = p->coords }));
                    } else {
                        printf(PMU_PREFIX "OFF CHIP First load complete at cycle %d\n", PMU_COORDS(p), p->cycle);
                        PMU_SET(p, load_in_progress, false);
                        pmu_check_token_id((TokID)PMU_GET(p, next_load_addr).orig_token, "orig_token(clear first_valid offchip self-load)");
                        p->mems.first_valid[PMU_GET(p, next_load_addr).orig_token] = false; // mark token as complete
                    }
                }
            } 
            return;
        }
        pmu_check_onchip_addr(p, loc, "load(self):next_valid");
        if (!p->mems.next_valid[loc.set][loc.frame]) {
            printf(PMU_PREFIX "Load complete at cycle %d\n", PMU_COORDS(p), p->cycle);
            PMU_SET(p, load_in_progress, false);
            if (deallocate) {
                printf(PMU_PREFIX "Deallocate. %d\n", PMU_COORDS(p), p->cycle);
                pmu_check_token_id((TokID)PMU_GET(p, next_load_addr).orig_token, "orig_token(clear first_valid)");
                p->mems.first_valid[PMU_GET(p, next_load_addr).orig_token] = false; // mark token as complete
                TokID tid = PMU_GET(p, next_load_addr).orig_token;
                PMU_SET(p, dealloc_walk_active, true);
                PMU_SET(p, dealloc_walk_addr, p->mems.first_entry[tid]);
            }
        } else {
            printf(PMU_PREFIX "Chaining load at cycle %d\n", PMU_COORDS(p), p->cycle);
            pmu_check_onchip_addr(p, loc, "load(self):next_valid");
            StorageAddr n = loc.frame == FRPS-1 ? (pmu_check_onchip_addr(p, loc, "load(self):next_ptr"), p->mems.next_ptr[loc.set])
                                                : (StorageAddr){.coords = loc.coords, .set = loc.set, .frame = loc.frame + 1};
            PMU_SET(p, next_load_addr, ((LoadState){.addr = n, .deallocate = deallocate, .st = PMU_GET(p, next_load_addr).st, .orig_token = PMU_GET(p, next_load_addr).orig_token, .requestor = p->coords}));
        }
        pmu_check_onchip_addr(p, loc, "load(self)->mem_read");
        fifo_enq(&p->ports.out_mem_read, msg_mem_read(p->coords, MR_FromLoadSelf, loc, deallocate, st, p->coords));
        return;
    }

    end_of_ongoing_loads: ;

    // handle incoming load requests second (neighbor wants data)
    bool hasLoadForNeighbor = false;
    StorageAddr loc;
    bool deallocate;
    Coords original_requestor;
    if (PMU_GET(p, loading_for_neighbor)) {
        printf(PMU_PREFIX "Continuing load for neighbor at cycle %d\n", PMU_COORDS(p), p->cycle);
        hasLoadForNeighbor = true;
        loc = PMU_GET(p, next_load_for_neighbor).addr;
        deallocate = PMU_GET(p, next_load_for_neighbor).deallocate;
        original_requestor = PMU_GET(p, next_load_for_neighbor).requestor;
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
                    printf(PMU_PREFIX "Handling load request from neighbor at cycle %d\n", PMU_COORDS(p), p->cycle);
                    loc = m.req.loc;
                    deallocate = m.req.deallocate;
                    hasLoadForNeighbor = true;
                    original_requestor = m.origin;
                }
            }
            PMU_SET(p, rr_reqdata, (d + 1) % DIRS);
            break;
        }
    }
    if (hasLoadForNeighbor) {
        printf(PMU_PREFIX "Loading for neighbor at cycle %d\n", PMU_COORDS(p), p->cycle);
        if (!pmu_is_offchip_addr(loc) && coords_eq(&loc.coords, &p->coords)) pmu_check_onchip_addr(p, loc, "load(neighbor)->mem_read");
        fifo_enq(&p->ports.out_mem_read, msg_mem_read(p->coords, MR_FromReq, loc, deallocate, (StopToken) {0}, original_requestor));
        StorageAddr next = loc.frame == FRPS-1 ? (pmu_check_onchip_addr(p, loc, "load(neighbor):next_ptr"), p->mems.next_ptr[loc.set])
                                              : (StorageAddr){.coords = loc.coords, .set = loc.set, .frame = loc.frame + 1};
        if (!pmu_is_offchip_addr(loc)) pmu_check_onchip_addr(p, loc, "load(neighbor):next_valid");
        if (p->mems.next_valid[loc.set][loc.frame] && coords_eq(&next.coords, &p->coords)) {
            PMU_SET(p, loading_for_neighbor, true);
            printf(PMU_PREFIX "Next load for neighbor is also from here\n", PMU_COORDS(p));
            PMU_SET(p, next_load_for_neighbor, ((LoadState) { .addr = next, .deallocate = deallocate, .st = {0}, .orig_token = 0, .requestor = original_requestor }));
        } else {
            PMU_SET(p, loading_for_neighbor, false);
            printf(PMU_PREFIX "Next load for neighbor is NOT from here, it's at (%d, %d)\n", PMU_COORDS(p), next.coords.x, next.coords.y);
            printf(PMU_PREFIX "next valid is %d for set %d frame %d at cycle %d\n", PMU_COORDS(p), p->mems.next_valid[loc.set][loc.frame], loc.set, loc.frame, p->cycle);
        }
        return;
    }

    // then issue our own self load (from token_in) if ready (simplified)
    // printf(PMU_PREFIX "Before processing token at cycle %d\n", PMU_COORDS(p), p->cycle);
    Message tk;
    if (fifo_peek(&p->ports.token_in, &tk) && (tk.tag != MSG_TOKEN || (pmu_check_token_id((TokID)tk.tk.id, "token_in.id(peek)"), p->mems.first_valid[tk.tk.id] == false))) {
        printf("[PMU %d, %d] Not loading from token\n", p->coords.x, p->coords.y);
        return; // no valid token at head of fifo
    }
    if (!PMU_GET(p, load_in_progress) && fifo_take_tag(&p->ports.token_in, MSG_TOKEN, &tk)) {
        PMU_SET(p, input_token_st, tk.tk.st);
        printf(PMU_PREFIX "Processing token %d with stop token %d at cycle %d\n", PMU_COORDS(p), tk.tk.id, tk.tk.st, p->cycle);
        TokID id = tk.tk.id;
        pmu_check_token_id(id, "token_in.id(take)");
        if (p->mems.first_valid[id]) {
            StorageAddr loc = p->mems.first_entry[id];
            if (!coords_eq(&loc.coords, &p->coords)) {
                printf(PMU_PREFIX "Load going to neighbor at cycle %d\n", PMU_COORDS(p), p->cycle);
                int dir = routing_direction(&p->coords, &loc.coords);
                pmu_check_dir(dir, "routing_direction(load->neighbor)");
                if (!fifo_empty(&p->ports.out_req_data[dir])) return; // can't enqueue yet
                fifo_enq(&p->ports.out_req_data[dir], msg_load_req(p->coords, loc, tk.tk.deallocate, loc.coords));
                WIRE_SET(p, data_req_in_flight, true);
                printf(PMU_PREFIX "Updated data_req_in_flight to true at cycle %d\n", PMU_COORDS(p), p->cycle);
                PMU_SET(p, load_in_progress, true);
                return;
            } 
            if (loc.set == -1) {
                printf(PMU_PREFIX "Load going to OFF-CHIP at cycle %d\n", PMU_COORDS(p), p->cycle);
                if (!PMU_GET(p, off_chip_in_progress) && !PMU_GET(p, off_chip_ready)) {
                    offchip_pipeline_read(p, &p->offchip_read_result, tk.tk.deallocate);
                    PMU_SET(p, off_chip_in_progress, true);
                } else if (PMU_GET(p, off_chip_ready)) {
                    // If off-chip is ready, we can process the read result
                    printf(PMU_PREFIX "Processing off-chip read result at cycle %d\n", PMU_COORDS(p), p->cycle);
                    if (PMU_GET(p, off_chip_load_num_read) < PMU_GET(p, off_chip_load_num_total)) {
                        printf(PMU_PREFIX "Off-chip read result valid at index 0\n", PMU_COORDS(p));
                        PMU_SET(p, off_chip_load_num_read, PMU_GET(p, off_chip_load_num_read) + 1);
                        if (PMU_GET(p, off_chip_load_num_read) == PMU_GET(p, off_chip_load_num_total) - 1) {
                            PMU_SET(p, off_chip_ready, false);
                        }
                        PMU_BOUNDS_CHECK_I((int)PMU_GET(p, off_chip_load_num_read), NUM_OFF_CHIP_PIPELINED, "offchip_read_result index (token serve)");
                        fifo_enq(&p->ports.data_out, msg_data(p->coords, p->offchip_read_result.out[PMU_GET(p, off_chip_load_num_read)].t, p->offchip_read_result.out[0].st));
                        if (p->offchip_read_result.next_valid[PMU_GET(p, off_chip_load_num_read)]) {
                            printf(PMU_PREFIX "OFF CHIP Initializing next load at cycle %d\n", PMU_COORDS(p), p->cycle);
                            PMU_SET(p, load_in_progress, true);
                            PMU_SET(p, next_load_addr, ((LoadState) { .addr = p->offchip_read_result.next_ptr[PMU_GET(p, off_chip_load_num_read)], .deallocate = tk.tk.deallocate, .st = tk.tk.st, .orig_token = id, .requestor = p->coords }));
                        } else {
                            printf(PMU_PREFIX "OFF CHIP First load complete at cycle %d\n", PMU_COORDS(p), p->cycle);
                            PMU_SET(p, load_in_progress, false);
                            p->mems.first_valid[id] = false; // mark token as complete
                        }
                    }
                }
                return;
            }
            pmu_check_onchip_addr(p, loc, "load(self)->mem_read(serve)");
            fifo_enq(&p->ports.out_mem_read, msg_mem_read(p->coords, MR_FromLoadServe, loc, tk.tk.deallocate, tk.tk.st, p->coords));
            printf(PMU_PREFIX "Issued enqueue for self load at cycle %d\n", PMU_COORDS(p), p->cycle);
            if (p->mems.next_valid[loc.set][loc.frame]) {
                printf(PMU_PREFIX "Initializing next load at cycle %d\n", PMU_COORDS(p), p->cycle);
                PMU_SET(p, load_in_progress, true);
                StorageAddr n = loc.frame == FRPS-1 ? (pmu_check_onchip_addr(p, loc, "load(self):next_ptr(serve)"), p->mems.next_ptr[loc.set])
                                                    : (StorageAddr){.coords = loc.coords, .set = loc.set, .frame = loc.frame + 1};
                PMU_SET(p, next_load_addr, ((LoadState) { .addr = n, .deallocate = tk.tk.deallocate, .st = tk.tk.st, .orig_token = id, .requestor = p->coords }));
            } else if (tk.tk.deallocate) {
                printf(PMU_PREFIX "First load complete at cycle %d\n", PMU_COORDS(p), p->cycle);
                PMU_SET(p, load_in_progress, false);
                p->mems.first_valid[id] = false; // mark token as complete
            } else {
                printf(PMU_PREFIX "First load complete (no dealloc) at cycle %d\n", PMU_COORDS(p), p->cycle);
            }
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
                printf(PMU_PREFIX "LOADING DATA from mem[set=%d][frame=%d] at cycle %d\n", PMU_COORDS(p), m.mem_read.loc.set, m.mem_read.loc.frame, p->cycle);
                fifo_enq(&p->ports.data_out, msg_data(p->coords, tt.t, tt.st));
                break;
            }
            case MR_FromReq: {
                pmu_check_onchip_addr(p, m.mem_read.loc, "mem_read_response(req)->mem");
                TaggedTile tt = p->mems.mem[m.mem_read.loc.set][m.mem_read.loc.frame];
                bool has_next = p->mems.next_valid[m.mem_read.loc.set][m.mem_read.loc.frame];
                printf(PMU_PREFIX "LOADING DATA from mem[set=%d][frame=%d] at cycle %d with has_next=%d\n", PMU_COORDS(p), m.mem_read.loc.set, m.mem_read.loc.frame, p->cycle, has_next);                
                StorageAddr next = m.mem_read.loc.frame == FRPS-1 ? p->mems.next_ptr[m.mem_read.loc.set] : (StorageAddr){.coords = m.mem_read.loc.coords, .set = m.mem_read.loc.set, .frame = m.mem_read.loc.frame + 1};
                DataWithNext dw = {.data = tt, .loc = m.mem_read.loc, .has_next = has_next, .next = next};
                printf(PMU_PREFIX "Mem read response for req load at cycle %d, has next=%d. Loc was (%d, %d), %d, %d\n", PMU_COORDS(p), p->cycle, has_next, m.mem_read.loc.coords.x, m.mem_read.loc.coords.y, m.mem_read.loc.set, m.mem_read.loc.frame);
                fifo_enq(&p->ports.noc_data_out, msg_load(p->coords, dw, m.mem_read.requestor));
                printf(PMU_PREFIX "Sent LOAD response with next set of %d at cycle %d\n", PMU_COORDS(p), dw.next.set, p->cycle);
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
        printf(PMU_PREFIX "No next to load, rank.st %d, next_load_addr st: %d at cycle %d\n", PMU_COORDS(p), p->rank.st, PMU_GET(p, next_load_addr).st.st, p->cycle);
        // int out_rank = p->rank.st + PMU_GET(p, next_load_addr).st.st;
        int out_rank = p->rank.st + PMU_GET(p, input_token_st).st;
        m.dw.data.st = (StopToken) { out_rank };
    } 
    // if (!m.dw.has_next || !coords_eq(&m.dw.next.coords, &m.dw.loc.coords)) { 
    if (!m.dw.has_next) { 
        PMU_SET(p, load_in_progress, false);
        WIRE_SET(p, data_req_in_flight, false);
        // p->mems.first_valid[PMU_GET(p, next_load_addr).orig_token] = false; // mark token as complete
        printf(PMU_PREFIX "Setting data_req_in_flight to false at cycle %d\n", PMU_COORDS(p), p->cycle);
        TokID tid = PMU_GET(p, next_load_addr).orig_token;
        p->mems.first_valid[tid] = false;
        if (PMU_GET(p, next_load_addr).deallocate) {
            PMU_SET(p, dealloc_walk_active, true);
            PMU_SET(p, dealloc_walk_addr, p->mems.first_entry[tid]);
        }
    }
    if (!coords_eq(&m.dw.loc.coords, &m.dw.next.coords)) {
        WIRE_SET(p, data_req_in_flight, false);
    }
    printf(PMU_PREFIX "Setting next_load_addr to has_next: %d, loc: (%d, %d), %d %d at cycle %d\n", PMU_COORDS(p), m.dw.has_next, m.dw.next.coords.x, m.dw.next.coords.y, m.dw.next.set, m.dw.next.frame, p->cycle);
    printf(PMU_PREFIX "Has load_in_progress %d and data_req_in_flight %d at cycle %d\n", PMU_COORDS(p), PMU_GET(p, load_in_progress), NOW_FLAG(p, data_req_in_flight), p->cycle);
    PMU_SET(p, next_load_addr, ((LoadState){.addr = m.dw.next, .deallocate = PMU_GET(p, next_load_addr).deallocate, .st = PMU_GET(p, next_load_addr).st, .orig_token = PMU_GET(p, next_load_addr).orig_token, .requestor = p->coords}));
    // emit to local data_out
    printf(PMU_PREFIX "Emitting neighbor loaded data at cycle %d\n", PMU_COORDS(p), p->cycle);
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
                printf(PMU_PREFIX "Received update pointer for next set %d at cycle %d\n", PMU_COORDS(p), m.upd.next.set, p->cycle);
                printf(PMU_PREFIX "Staging link between (%d, %d), %d, %d -> (%d, %d), %d, %d at cycle %d\n", PMU_COORDS(p), m.upd.prev.coords.x, m.upd.prev.coords.y, m.upd.prev.set, m.upd.prev.frame, m.upd.next.coords.x, m.upd.next.coords.y, m.upd.next.set, m.upd.next.frame, p->cycle);
            }
        }
    }
}

static inline void pmu_reset_set_metadata(PMU* p, uint16_t set) {
    // Clear frame-level link info
    for (int f = 0; f < FRPS; ++f) {
        p->mems.next_valid[set][f] = false;
    }

    // Clear set-level next ptr
    // p->mems.next_ptr[set].set   = 0;
    // p->mems.next_ptr[set].frame = 0;
    // p->mems.next_ptr[set].coords = p->coords;
}

static void ph_receive_dealloc_walk(PMU* p) {
    for (int i = 0; i < DIRS; ++i) {
        int d = (PMU_GET(p, rr_dealloc_walk) + i) % DIRS; 
        Message m;

        // First try RETs (so origin can resume quickly), then REQs, or vice versa.
        if (fifo_take_tag(&p->ports.in_dealloc[d], MSG_DEALLOC_WALK_RET, &m)) {
            // Maybe forward if not for us
            if (!coords_eq(&m.target, &p->coords)) {
                int dir = routing_direction(&p->coords, &m.target);
                if (!fifo_full(&p->ports.out_dealloc[dir])) {
                    fifo_enq(&p->ports.out_dealloc[dir], m);
                }
                PMU_SET(p, rr_dealloc_walk, (d + 1) % DIRS);
                return;
            }

            // This is a RET to *us* (origin of the walk).
            bool has_next = m.has_next;
            StorageAddr next = m.loc;

            if (!has_next) {
                // Done: no more sets anywhere
                PMU_SET(p, dealloc_walk_active, false);
            } else {
                PMU_SET(p, dealloc_walk_addr, next);
                PMU_SET(p, dealloc_walk_active, true);
            }

            PMU_SET(p, rr_dealloc_walk, (d + 1) % DIRS);
            return;
        }

        if (fifo_take_tag(&p->ports.in_dealloc[d], MSG_DEALLOC_WALK_REQ, &m)) {
            // Forward if not at target yet
            if (!coords_eq(&m.target, &p->coords)) {
                int dir = routing_direction(&p->coords, &m.target);
                if (!fifo_full(&p->ports.out_dealloc[dir])) {
                    fifo_enq(&p->ports.out_dealloc[dir], m);
                }
                PMU_SET(p, rr_dealloc_walk, (d + 1) % DIRS);
                return;
            }

            // We are the PMU owning this segment. Walk locally over sets.
            StorageAddr cur = m.loc;
            StorageAddr next = cur;
            bool has_next = true;

            // Free all sets we own in this contiguous segment
            while (has_next && coords_eq(&cur.coords, &p->coords)) {
                
                // Move to next set in chain
                StorageAddr candidate = p->mems.next_ptr[cur.set];
                for (int f = 0; f < FRPS; ++f) {
                    if (!p->mems.next_valid[cur.set][f]) {
                        printf(PMU_PREFIX "Dealloc-walk: no next for set %d frame %d at cycle %d\n",
                            PMU_COORDS(p), cur.set, f, p->cycle);
                            has_next = false;
                        break;
                    } else {
                        p->mems.next_valid[cur.set][f] = false; // clear next_valid as we go
                    }
                }
                p->space.free_set(p->space.ctx, cur.set);
                pmu_reset_set_metadata(p, cur.set);
                printf(PMU_PREFIX "Dealloc-walk: freed set %d at cycle %d\n",
                        PMU_COORDS(p), cur.set, p->cycle);
                    
                // stop if there is no next set, or we leave this PMU
                if ((int)candidate.set == -1 ||
                    !coords_eq(&candidate.coords, &p->coords)) {
                    next = candidate;
                    break;
                }

                cur = candidate;
            }

            // Send RET back to the origin with 'next' (or set=-1 if done)
            int dir_back = routing_direction(&p->coords, &m.origin);
            if (!fifo_full(&p->ports.out_dealloc[dir_back])) {
                fifo_enq(&p->ports.out_dealloc[dir_back],
                         msg_dealloc_walk_ret(p->coords, next, m.origin, has_next));
            }

            PMU_SET(p, rr_dealloc_walk, (d + 1) % DIRS);
            return;
        }
    }
}


static void ph_handle_end_token_data_in(PMU* p) {
    Message m;
    if (fifo_peek(&p->ports.data_in, &m) && m.tag == MSG_END) {
        printf(PMU_PREFIX "Received END on data_in at cycle %d, port out is full? %d\n", PMU_COORDS(p), p->cycle, fifo_full(&p->ports.token_out));
        fflush(stdout);
    }
    if (fifo_empty(&p->ports.token_out) && fifo_take_tag(&p->ports.data_in, MSG_END, &m)) {
        fifo_enq(&p->ports.token_out, msg_end());
    }
}

static void ph_handle_end_token_token_in(PMU* p) {
    Message m;
    if (!PMU_GET(p, load_in_progress) && !PMU_GET(p, data_req_in_flight) && fifo_empty(&p->ports.in_mem_read)) {
        if (fifo_empty(&p->ports.data_out) && fifo_take_tag(&p->ports.token_in, MSG_END, &m)) {
            printf(PMU_PREFIX "Received END on token_in at cycle %d\n", PMU_COORDS(p), p->cycle);
            fflush(stdout);
            fifo_enq(&p->ports.data_out, msg_end());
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
    if (p->wires_valid.off_chip_latency_counter) {
        PMU_SET(p, off_chip_latency_counter, p->wires.off_chip_latency_counter);
    }
}

void pmu_tick_compute(PMU* p) {
    // === Your per-cycle order === THIS IS LOCKED IN, MATTERS FOR WIRING
    pmu_begin_tick(p);
    ph_handle_end_token_data_in(p);
    ph_handle_end_token_token_in(p);
    ph_receive_dealloc(p);
    ph_receive_dealloc_walk(p);
    ph_mem_read_response(p);
    ph_receive_update_pointer(p);
    ph_recv_data_from_neighbor(p);
    ph_load_for_self_or_neighbor(p);
    ph_recv_space_request_and_respond(p);
    ph_receive_space_responses(p);
    ph_store_from_self_or_neighbor(p);
    ph_allocate_or_request_space(p);

    if (PMU_GET(p, dealloc_walk_active)) {
        printf(PMU_PREFIX "Deallocation walk active at cycle %d\n",
            PMU_COORDS(p), p->cycle);

        StorageAddr a = PMU_GET(p, dealloc_walk_addr);
        if ((int)a.set == -1) {
            // Nothing to do, just turn off the walk
            PMU_SET(p, dealloc_walk_active, false);
            printf(PMU_PREFIX "Dealloc-walk: reached end of chain at cycle %d\n",
                PMU_COORDS(p), p->cycle);
            goto done_dealloc_walk;
        }

        // Case 1: segment is remote: hand off to that PMU and pause locally.
        if (!coords_eq(&a.coords, &p->coords)) {
            printf(PMU_PREFIX "Dealloc-walk: remote segment at (%d, %d), sending request at cycle %d\n",
                PMU_COORDS(p), a.coords.x, a.coords.y, p->cycle);
            int dir = routing_direction(&p->coords, &a.coords);
            if (!fifo_full(&p->ports.out_dealloc[dir])) {
                fifo_enq(&p->ports.out_dealloc[dir],
                        msg_dealloc_walk_req(p->coords, a, a.coords));
                // we are now waiting for a RET from someone
                PMU_SET(p, dealloc_walk_active, false);
            }
            // either we enqueued or will try next cycle; don't advance anything else
            goto done_dealloc_walk;
        }

        // Case 2: local segment: free this set and jump to next distinct set
        // Jump directly to next set in the chain (set-level pointer)
        StorageAddr next = p->mems.next_ptr[a.set];
        bool has_next = true;
        for (int f = 0; f < FRPS; ++f) {
            if (!p->mems.next_valid[a.set][f]) {
                printf(PMU_PREFIX "Dealloc-walk: no next set after %d at cycle %d\n",
                    PMU_COORDS(p), a.set, p->cycle);
                has_next = false;
                break;
            } 
        }
        // free previous set
        if (a.set != (uint16_t)-1) {
            p->space.free_set(p->space.ctx, a.set);
            pmu_reset_set_metadata(p, a.set);
            printf(PMU_PREFIX "Deallocated set %d at cycle %d\n",
                PMU_COORDS(p), a.set, p->cycle);
        }

        // If next is valid and on us, keep walking locally
        if (has_next && coords_eq(&next.coords, &p->coords)) {
            PMU_SET(p, dealloc_walk_addr, next);
            printf(PMU_PREFIX "Dealloc-walk: continuing locally to set %d at cycle %d\n",
                PMU_COORDS(p), next.set, p->cycle);
        } else if (has_next) {
            // Next is remote: send it out next tick via the branch above
            PMU_SET(p, dealloc_walk_addr, next);
            printf(PMU_PREFIX "Dealloc-walk: next segment remote at (%d, %d), set %d at cycle %d\n",
                PMU_COORDS(p), next.coords.x, next.coords.y, next.set, p->cycle);
            // keep dealloc_walk_active = true; we'll hit the "remote" path next cycle
        } else {
            // No more sets anywhere
            PMU_SET(p, dealloc_walk_active, false);
        }

    done_dealloc_walk: ;
    }

    if (NOW_VAL(p, off_chip_latency_counter) > 0) {
        PMU_SET(p, off_chip_latency_counter, NOW_VAL(p, off_chip_latency_counter) - 1);
        if (NOW_VAL(p, off_chip_latency_counter) == 1) {
            PMU_SET(p, off_chip_ready, true);
            PMU_SET(p, off_chip_in_progress, false);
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
        if (prev.set == -1) {
            offchip_upd_next(p, prev, next);
            printf(PMU_PREFIX "Called offchip_upd_next for staged link at cycle %d: prev=(%d, %d), %d, %d -> next=(%d, %d), %d, %d\n", PMU_COORDS(p), p->cycle, p->upd.buf[i].prev.coords.x, p->upd.buf[i].prev.coords.y, p->upd.buf[i].prev.set, p->upd.buf[i].prev.frame, p->upd.buf[i].next.coords.x, p->upd.buf[i].next.coords.y, p->upd.buf[i].next.set, p->upd.buf[i].next.frame);
        } else {
            pmu_check_onchip_addr(p, prev, "apply_meta(prev)");
            if (prev.set != next.set) {
                printf(PMU_PREFIX "Applying staged link at cycle %d: prev=(%d, %d), %d, %d -> next=(%d, %d), %d, %d\n", PMU_COORDS(p), p->cycle, p->upd.buf[i].prev.coords.x, p->upd.buf[i].prev.coords.y, p->upd.buf[i].prev.set, p->upd.buf[i].prev.frame, p->upd.buf[i].next.coords.x, p->upd.buf[i].next.coords.y, p->upd.buf[i].next.set, p->upd.buf[i].next.frame);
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
        // pump(p, &p->ports.out_data[d],      &q->ports.in_data[od], "data");
    }
    pump(p, &p->ports.out_mem_read, &p->ports.in_mem_read, "mem read");
    // Apply all persistent writes *once*
    pmu_apply_meta(p);
    pmu_apply_regs(p);
    p->cycle++;
}
