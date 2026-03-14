// pmu.c -- PMU state machine (core logic)
#include "pmu.h"
#include <string.h>

// ---------------------------------------------------------------------------
// Initialization
// ---------------------------------------------------------------------------
void pmu_init_v2(PMU* p, uint16_t x, uint16_t y, uint32_t rank) {
    memset(p, 0, sizeof(PMU));
    p->x = x;
    p->y = y;
    p->rank = rank;
    p->epoch = 0;
    p->cycle = 0;

    p->cur.last_written      = NONE(OptStorageLocation);
    p->cur.next_pending_load = NONE(OptStorageLocation);
    p->cur.pending_token_out = NONE(OptTokenOut);
    p->cur.next_free         = NONE(OptStorageLocation);
    p->cur.head              = NONE(OptStorageLocation);
    p->cur.load_issued       = false;
    p->cur.space_req_in_flight = false;
    p->cur.input_token_dealloc = false;
    p->cur.input_token_st    = (StopToken){0};

    freelist_init(&p->freelist, SETS);
    freelist_init(&p->offchip.freelist, OFFCHIP_SETS);
    lbuf_init(&p->load_buf);

    for (int s = 0; s < SETS; ++s)
        for (int f = 0; f < FRPS; ++f)
            p->next_kind[s][f] = NEXT_PENDING;

    for (int s = 0; s < OFFCHIP_SETS; ++s)
        for (int f = 0; f < OFFCHIP_FRPS; ++f)
            p->offchip.next_kind[s][f] = NEXT_PENDING;

    for (int d = 0; d < DIRS; ++d) {
        fifo_init(&p->in_req_space[d]);  fifo_init(&p->out_req_space[d]);
        fifo_init(&p->in_rsp_space[d]);  fifo_init(&p->out_rsp_space[d]);
        fifo_init(&p->in_dealloc[d]);    fifo_init(&p->out_dealloc[d]);
        fifo_init(&p->in_upd[d]);        fifo_init(&p->out_upd[d]);
        fifo_init(&p->in_req_data[d]);   fifo_init(&p->out_req_data[d]);
        p->has_nb[d] = false;
    }
    fifo_init(&p->noc_in);
    fifo_init(&p->noc_out);

    p->data_in  = (WirePort){0};
    p->token_in = (WirePort){0};
    p->data_out = (WirePort){0};
    p->token_out = (WirePort){0};
}

// ---------------------------------------------------------------------------
// Phase 1: accept_inputs -- THE ONLY place that reads data_in/token_in
// ---------------------------------------------------------------------------
static void ph_accept_inputs(PMU* p) {
    // Only consume new data if staging is empty (preserves unconsumed data from previous tick)
    if (!p->staged_data.has_data && p->data_in.has_data && !p->data_in.accepted) {
        CPortMsg* pm = &p->data_in.payload;
        if (pm->tag == 0) { // C_DATA
            p->staged_data.has_data = true;
            memcpy(&p->staged_data.data.t, &pm->tile, sizeof(Tile));
            p->staged_data.data.st = (StopToken){ (int8_t)pm->st };
            p->data_in.accepted = true;
            PMU_PRINTF(PMU_PREFIX "accept_inputs: consumed DATA st=%d\n",
                       PMU_COORDS(p), pm->st);
        } else if (pm->tag == 2) { // C_END
            p->data_in.accepted = true;
            PMU_PRINTF(PMU_PREFIX "accept_inputs: consumed END\n", PMU_COORDS(p));
        }
    }

    if (!p->staged_token.has_token && p->token_in.has_data && !p->token_in.accepted) {
        CPortMsg* pm = &p->token_in.payload;
        if (pm->tag == 1) { // C_TOKEN
            if (!IS_SOME(PMU_GET(p, next_pending_load)) && !PMU_GET(p, load_issued)) {
                p->staged_token.has_token = true;
                p->staged_token.head = unpack_loc(pm->loc_bits);
                p->staged_token.st = (StopToken){ (int8_t)pm->st };
                p->staged_token.dealloc = (pm->dealloc != 0);
                // Do NOT mark accepted yet -- token_in is dequeued only when
                // all tiles have been acked by BSV (see check_ack)
                PMU_PRINTF(PMU_PREFIX "accept_inputs: staged TOKEN head=(%u,%u,s%u,i%u) st=%d dealloc=%d\n",
                           PMU_COORDS(p),
                           p->staged_token.head.x, p->staged_token.head.y,
                           p->staged_token.head.set, p->staged_token.head.idx,
                           pm->st, p->staged_token.dealloc);
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Phase 2: check_ack -- THE ONLY place that reads data_out.accepted / token_out.accepted
// ---------------------------------------------------------------------------
static void ph_check_ack(PMU* p) {
    // Data out ack -- blocked if a previous remote dealloc hasn't been sent yet
    if (p->data_out.accepted && !p->pending_remote_dealloc) {
        PMU_PRINTF(PMU_PREFIX "check_ack: BSV acked data_out\n", PMU_COORDS(p));

        LoadBufEntry e;
        if (lbuf_peek(&p->load_buf, &e)) {
            lbuf_deq(&p->load_buf);
            p->stats.tiles_loaded++;

            // Incremental deallocation
            if (e.dealloc) {
                uint16_t frps = (e.loc.kind == LOC_OFFCHIP) ? OFFCHIP_FRPS : FRPS;
                bool last_frame_of_set = (e.loc.idx == frps - 1)
                    || IS_NONE(e.next)
                    || (IS_SOME(e.next) && UNWRAP(e.next).set != e.loc.set);

                if (last_frame_of_set) {
                    if (loc_is_local(&e.loc, p->x, p->y)) {
                        if (e.loc.kind == LOC_OFFCHIP) {
                            if (!freelist_is_free(&p->offchip.freelist, e.loc.set)) {
                                freelist_free_safe(&p->offchip.freelist, e.loc.set);
                                pmu_reset_set_metadata(p, e.loc.set, LOC_OFFCHIP);
                            }
                        } else {
                            if (!freelist_is_free(&p->freelist, e.loc.set)) {
                                freelist_free_safe(&p->freelist, e.loc.set);
                                pmu_reset_set_metadata(p, e.loc.set, LOC_ONCHIP);
                            }
                        }
                        p->stats.sets_freed++;
                        PMU_PRINTF(PMU_PREFIX "check_ack: freed local set %u (kind=%d)\n",
                                   PMU_COORDS(p), e.loc.set, e.loc.kind);
                    } else {
                        int dir = routing_direction(p->x, p->y, e.loc.x, e.loc.y);
                        Message dm = msg_dealloc(p->x, p->y, e.loc, e.loc.x, e.loc.y);
                        if (dir != DIR_NONE && !fifo_full(&p->out_dealloc[dir])) {
                            fifo_enq(&p->out_dealloc[dir], dm);
                            PMU_PRINTF(PMU_PREFIX "check_ack: sent MSG_DEALLOC for remote set %u on (%u,%u)\n",
                                       PMU_COORDS(p), e.loc.set, e.loc.x, e.loc.y);
                        } else {
                            p->pending_remote_dealloc = true;
                            p->pending_dealloc_msg = dm;
                            PMU_PRINTF(PMU_PREFIX "check_ack: deferred MSG_DEALLOC for set %u (FIFO full)\n",
                                       PMU_COORDS(p), e.loc.set);
                        }
                    }
                }
            }

            // Dequeue token_in when last tile of stream is acked
            if (IS_NONE(e.next)) {
                p->token_in.accepted = true;
                PMU_SET(p, next_pending_load, NONE(OptStorageLocation));
                PMU_SET(p, load_issued, false);
                p->stats.tokens_consumed++;
                PMU_PRINTF(PMU_PREFIX "check_ack: last tile acked, dequeued token_in\n",
                           PMU_COORDS(p));
            }
        }

        p->data_out.has_data = false;
        p->data_out.accepted = false;
    }

    // Token out ack
    if (p->token_out.accepted) {
        PMU_PRINTF(PMU_PREFIX "check_ack: BSV acked token_out\n", PMU_COORDS(p));
        p->token_out.has_data = false;
        p->token_out.accepted = false;
    }
}

// ---------------------------------------------------------------------------
// Phase 3: drain_stale_loads
// ---------------------------------------------------------------------------
static void ph_drain_stale_loads(PMU* p) {
    LoadBufEntry e;
    while (lbuf_peek(&p->load_buf, &e) && e.epoch < p->epoch) {
        lbuf_deq(&p->load_buf);
        p->stats.stale_discards++;
        PMU_PRINTF(PMU_PREFIX "drain_stale: discarded entry epoch=%u (current=%u)\n",
                   PMU_COORDS(p), e.epoch, p->epoch);
    }
}

// ---------------------------------------------------------------------------
// Phase 4: handle_transit_in -- process control messages from neighbors
// ---------------------------------------------------------------------------
static void ph_handle_transit_in(PMU* p) {
    for (int d = 0; d < DIRS; ++d) {
        Message m;

        // MSG_DEALLOC -- peek first, only dequeue when we can fully handle it
        if (fifo_peek(&p->in_dealloc[d], &m) && m.tag == MSG_DEALLOC) {
            if (m.target_x == p->x && m.target_y == p->y) {
                fifo_deq(&p->in_dealloc[d], &m);
                if (m.dealloc_msg.loc.kind == LOC_OFFCHIP) {
                    freelist_free(&p->offchip.freelist, m.dealloc_msg.loc.set);
                    pmu_reset_set_metadata(p, m.dealloc_msg.loc.set, LOC_OFFCHIP);
                } else {
                    freelist_free(&p->freelist, m.dealloc_msg.loc.set);
                    pmu_reset_set_metadata(p, m.dealloc_msg.loc.set, LOC_ONCHIP);
                }
                p->stats.sets_freed++;
                PMU_PRINTF(PMU_PREFIX "transit_in: freed set %u from MSG_DEALLOC\n",
                           PMU_COORDS(p), m.dealloc_msg.loc.set);
            } else {
                int fwd = routing_direction(p->x, p->y, m.target_x, m.target_y);
                if (fwd != DIR_NONE && !fifo_full(&p->out_dealloc[fwd])) {
                    fifo_deq(&p->in_dealloc[d], &m);
                    fifo_enq(&p->out_dealloc[fwd], m);
                }
            }
        }

        // MSG_UPD_NEXT -- peek first
        if (fifo_peek(&p->in_upd[d], &m) && m.tag == MSG_UPD_NEXT) {
            if (m.target_x == p->x && m.target_y == p->y) {
                fifo_deq(&p->in_upd[d], &m);
                pmu_stage_link(p, m.upd.prev, m.upd.next, NEXT_SET);
                PMU_PRINTF(PMU_PREFIX "transit_in: staged UPD_NEXT prev=(%u,%u,s%u,i%u) -> next\n",
                           PMU_COORDS(p), m.upd.prev.x, m.upd.prev.y,
                           m.upd.prev.set, m.upd.prev.idx);
            } else {
                int fwd = routing_direction(p->x, p->y, m.target_x, m.target_y);
                if (fwd != DIR_NONE && !fifo_full(&p->out_upd[fwd])) {
                    fifo_deq(&p->in_upd[d], &m);
                    fifo_enq(&p->out_upd[fwd], m);
                }
            }
        }

        // MSG_REQ_LOAD -- peek first, only dequeue when we can respond
        if (fifo_peek(&p->in_req_data[d], &m) && m.tag == MSG_REQ_LOAD) {
            if (m.target_x == p->x && m.target_y == p->y) {
                StorageLocation loc = m.req_load.loc;
                bool can_serve = loc_is_local(&loc, p->x, p->y)
                    && loc.kind == LOC_ONCHIP
                    && !is_chain_pending(p, loc)
                    && !fifo_full(&p->noc_out);
                if (can_serve) {
                    fifo_deq(&p->in_req_data[d], &m);
                    TaggedTile tt = p->mem[loc.set][loc.idx];
                    NextKind nk = p->next_kind[loc.set][loc.idx];
                    OptStorageLocation nxt = NONE(OptStorageLocation);
                    if (nk == NEXT_FRAME)
                        nxt = SOME(OptStorageLocation,
                                   make_loc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1));
                    else if (nk == NEXT_SET)
                        nxt = SOME(OptStorageLocation, p->next_ptr[loc.set]);
                    fifo_enq(&p->noc_out,
                             msg_load(p->x, p->y, loc, tt, nxt,
                                      m.origin_x, m.origin_y, m.req_load.epoch));
                    PMU_PRINTF(PMU_PREFIX "transit_in: served REQ_LOAD for set=%u idx=%u\n",
                               PMU_COORDS(p), loc.set, loc.idx);
                }
            } else {
                int fwd = routing_direction(p->x, p->y, m.target_x, m.target_y);
                if (fwd != DIR_NONE && !fifo_full(&p->out_req_data[fwd])) {
                    fifo_deq(&p->in_req_data[d], &m);
                    fifo_enq(&p->out_req_data[fwd], m);
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Phase 5: handle_noc_in -- process tile messages from BSV NoC
// ---------------------------------------------------------------------------
static void ph_handle_noc_in(PMU* p) {
    Message m;
    if (!fifo_peek(&p->noc_in, &m)) return;

    if (m.tag == MSG_STORE && m.target_x == p->x && m.target_y == p->y) {
        fifo_deq(&p->noc_in, &m);
        StorageLocation loc = m.store_load.loc;
        assert(loc.kind == LOC_ONCHIP && loc.set < SETS && loc.idx < FRPS);
        p->mem[loc.set][loc.idx] = m.store_load.data;
        p->next_kind[loc.set][loc.idx] = NEXT_NONE;
        if (loc.idx > 0) {
            pmu_stage_link(p, make_loc(loc.kind, loc.x, loc.y, loc.set, loc.idx - 1),
                           loc, NEXT_FRAME);
        }
        p->stats.tiles_stored++;
        PMU_PRINTF(PMU_PREFIX "noc_in: stored MSG_STORE at set=%u idx=%u\n",
                   PMU_COORDS(p), loc.set, loc.idx);
    } else if (m.tag == MSG_LOAD && m.target_x == p->x && m.target_y == p->y) {
        if (lbuf_full(&p->load_buf)) return;
        fifo_deq(&p->noc_in, &m);
        if (m.epoch < p->epoch) {
            p->stats.stale_discards++;
            PMU_PRINTF(PMU_PREFIX "noc_in: discarded stale MSG_LOAD epoch=%u\n",
                       PMU_COORDS(p), m.epoch);
            return;
        }
        LoadBufEntry entry = {
            .data    = m.store_load.data,
            .loc     = m.store_load.loc,
            .next    = m.store_load.next,
            .epoch   = m.epoch,
            .dealloc = PMU_GET(p, input_token_dealloc),
        };
        lbuf_enq(&p->load_buf, entry);

        // Advance load continuation: set next_pending_load from the response
        if (!p->mask.next_pending_load_set && !p->mask.load_issued_set) {
            if (IS_SOME(entry.next)) {
                PMU_SET(p, next_pending_load, entry.next);
                PMU_SET(p, load_issued, false);
            } else {
                PMU_SET(p, load_issued, true);
            }
        }

        PMU_PRINTF(PMU_PREFIX "noc_in: enqueued MSG_LOAD into load_buf\n", PMU_COORDS(p));
    }
}

// ---------------------------------------------------------------------------
// Phase 6: find_next_free -- allocate from freelist or request from neighbors
// ---------------------------------------------------------------------------
static void ph_find_next_free(PMU* p) {
    OptStorageLocation nf = NOW_VAL(p, next_free);
    bool req_inflight = NOW_VAL(p, space_req_in_flight);

    if (IS_SOME(nf) || req_inflight) return;

    // Try local allocation first
    uint16_t set;
    if (freelist_alloc(&p->freelist, &set)) {
        for (int i = 0; i < FRPS; ++i)
            p->next_kind[set][i] = NEXT_PENDING;
        StorageLocation loc = make_loc(LOC_ONCHIP, p->x, p->y, set, 0);
        WIRE_SET(p, next_free, SOME(OptStorageLocation, loc));
        p->stats.sets_allocated++;
        PMU_PRINTF(PMU_PREFIX "find_next_free: allocated local set %u\n",
                   PMU_COORDS(p), set);
        return;
    }

    // Local exhausted, try BFS from neighbors
    if (BFS_DEPTH > 0) {
        int num_reqs = 0;
        for (int d = 0; d < DIRS; ++d) {
            if (!p->has_nb[d]) continue;
            if (!fifo_full(&p->out_req_space[d])) {
                fifo_enq(&p->out_req_space[d], msg_req_space(p->x, p->y));
                num_reqs++;
            }
        }
        if (num_reqs > 0) {
            WIRE_SET(p, space_req_in_flight, true);
            WIRE_SET(p, num_space_reqs, num_reqs);
            p->space_resps_pending = num_reqs;
            PMU_PRINTF(PMU_PREFIX "find_next_free: sent %d space requests\n",
                       PMU_COORDS(p), num_reqs);
        } else { 
            // Fallback to off-chip
            uint16_t oset;
            if (freelist_alloc(&p->offchip.freelist, &oset)) {
                for (int i = 0; i < OFFCHIP_FRPS; ++i)
                    p->offchip.next_kind[oset][i] = NEXT_PENDING;
                StorageLocation loc = make_loc(LOC_OFFCHIP, p->x, p->y, oset, 0);
                WIRE_SET(p, next_free, SOME(OptStorageLocation, loc));
                PMU_PRINTF(PMU_PREFIX "find_next_free: allocated off-chip set %u\n",
                        PMU_COORDS(p), oset);
            }
        }
    } else {
        // Fallback to off-chip
        uint16_t oset;
        if (freelist_alloc(&p->offchip.freelist, &oset)) {
            for (int i = 0; i < OFFCHIP_FRPS; ++i)
                p->offchip.next_kind[oset][i] = NEXT_PENDING;
            StorageLocation loc = make_loc(LOC_OFFCHIP, p->x, p->y, oset, 0);
            WIRE_SET(p, next_free, SOME(OptStorageLocation, loc));
            PMU_PRINTF(PMU_PREFIX "find_next_free: allocated off-chip set %u\n",
                       PMU_COORDS(p), oset);
        }
    }
}

// ---------------------------------------------------------------------------
// Phase 6b: handle space responses
// ---------------------------------------------------------------------------
static void ph_handle_space_responses(PMU* p) {
    if (!NOW_VAL(p, space_req_in_flight)) return;

    bool got_yes = false;
    StorageLocation yes_loc = {0};

    for (int d = 0; d < DIRS; ++d) {
        Message m;
        if (fifo_peek(&p->in_rsp_space[d], &m) && m.tag == MSG_RSP_SPACE_YES) {
            OptStorageLocation cur_nf = NOW_VAL(p, next_free);
            if (IS_NONE(cur_nf) && !got_yes) {
                // Accept the set
                fifo_deq(&p->in_rsp_space[d], &m);
                p->space_resps_pending--;
                StorageLocation loc = make_loc(LOC_ONCHIP, m.space.loc.x, m.space.loc.y,
                                               m.space.loc.set, 0);
                WIRE_SET(p, next_free, SOME(OptStorageLocation, loc));
                got_yes = true;
                yes_loc = loc;
                p->stats.sets_allocated++;
                PMU_PRINTF(PMU_PREFIX "space_rsp: accepted set %u from (%u,%u)\n",
                           PMU_COORDS(p), m.space.loc.set, m.space.loc.x, m.space.loc.y);
            } else if (!fifo_full(&p->out_dealloc[d])) {
                // Return excess -- only dequeue if we can send the dealloc
                fifo_deq(&p->in_rsp_space[d], &m);
                p->space_resps_pending--;
                fifo_enq(&p->out_dealloc[d],
                         msg_dealloc(p->x, p->y, m.space.loc,
                                     m.space.loc.x, m.space.loc.y));
            }
            // If dealloc FIFO full: leave YES in inbox, retry next tick
        } else if (fifo_peek(&p->in_rsp_space[d], &m) && m.tag == MSG_RSP_SPACE_NO) {
            fifo_deq(&p->in_rsp_space[d], &m);
            p->space_resps_pending--;
        }
    }

    if (p->space_resps_pending <= 0) {
        WIRE_SET(p, space_req_in_flight, false);

        // If we were forwarding a request for another PMU, relay the result
        if (p->free_space_needs_resp) {
            int rd = p->free_space_response_dir;
            if (fifo_full(&p->out_rsp_space[rd])) {
                // Can't relay response yet -- keep needs_resp true, retry next tick
                // Also keep space_req_in_flight true so we don't re-request
                WIRE_SET(p, space_req_in_flight, true);
            } else if (got_yes) {
                fifo_enq(&p->out_rsp_space[rd], msg_rsp_yes(p->x, p->y, yes_loc));
                WIRE_SET(p, next_free, NONE(OptStorageLocation));
                p->free_space_needs_resp = false;
            } else {
                fifo_enq(&p->out_rsp_space[rd], msg_rsp_no(p->x, p->y));
                p->free_space_needs_resp = false;
            }
        }

        if (IS_NONE(NOW_VAL(p, next_free))) {
            uint16_t oset;
            if (freelist_alloc(&p->offchip.freelist, &oset)) {
                for (int i = 0; i < OFFCHIP_FRPS; ++i)
                    p->offchip.next_kind[oset][i] = NEXT_PENDING;
                StorageLocation loc = make_loc(LOC_OFFCHIP, p->x, p->y, oset, 0);
                WIRE_SET(p, next_free, SOME(OptStorageLocation, loc));
                PMU_PRINTF(PMU_PREFIX "space_rsp: fallback to off-chip set %u\n",
                           PMU_COORDS(p), oset);
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Phase 6c: handle space requests from neighbors
// ---------------------------------------------------------------------------
static void ph_handle_space_requests(PMU* p) {
    for (int d = 0; d < DIRS; ++d) {
        Message m;
        if (!(fifo_peek(&p->in_req_space[d], &m) && m.tag == MSG_REQ_SPACE)) continue;

        // Can we respond? Check output FIFO first
        if (fifo_full(&p->out_rsp_space[d])) continue;

        uint16_t set;
        if (freelist_alloc(&p->freelist, &set)) {
            fifo_deq(&p->in_req_space[d], &m);
            StorageLocation loc = make_loc(LOC_ONCHIP, p->x, p->y, set, 0);
            for (int i = 0; i < FRPS; ++i)
                p->next_kind[set][i] = NEXT_PENDING;
            fifo_enq(&p->out_rsp_space[d], msg_rsp_yes(p->x, p->y, loc));
            p->stats.sets_allocated++;
            PMU_PRINTF(PMU_PREFIX "space_req: gave set %u to dir=%d\n",
                       PMU_COORDS(p), set, d);
        } else if (m.current_depth < BFS_DEPTH && !NOW_VAL(p, space_req_in_flight)) {
            // Try forwarding -- check if any forward FIFO has space
            m.current_depth++;
            bool forwarded = false;
            int fwd_count = 0;
            for (int fd = 0; fd < DIRS; ++fd) {
                if (fd == d) continue;
                if (!p->has_nb[fd] || fifo_full(&p->out_req_space[fd])) continue;
                fifo_deq(&p->in_req_space[d], &m);
                fifo_enq(&p->out_req_space[fd], m);
                fwd_count++;
                forwarded = true;
                break;
            }
            if (forwarded) {
                WIRE_SET(p, space_req_in_flight, true);
                WIRE_SET(p, num_space_reqs, fwd_count);
                p->space_resps_pending = fwd_count;
                p->free_space_response_dir = d;
                p->free_space_needs_resp = true;
                PMU_PRINTF(PMU_PREFIX "space_req: forwarded req from dir=%d, depth=%d\n",
                           PMU_COORDS(p), d, m.current_depth);
            } else {
                fifo_deq(&p->in_req_space[d], &m);
                fifo_enq(&p->out_rsp_space[d], msg_rsp_no(p->x, p->y));
            }
        } else {
            fifo_deq(&p->in_req_space[d], &m);
            fifo_enq(&p->out_rsp_space[d], msg_rsp_no(p->x, p->y));
        }
    }
}

// ---------------------------------------------------------------------------
// Phase 7: store_next -- store from internal staging
// ---------------------------------------------------------------------------
static void ph_store_next(PMU* p) {
    if (!p->staged_data.has_data) return;

    OptStorageLocation nf = NOW_VAL(p, next_free);
    if (IS_NONE(nf)) {
        PMU_PRINTF(PMU_PREFIX "store_next: no free space, stalling\n", PMU_COORDS(p));
        return;
    }

    StorageLocation loc = UNWRAP(nf);
    TaggedTile tt = p->staged_data.data;
    StopEval se = processStopToken(tt.st, (StopToken){ (int8_t)p->rank });
    tt.st = se.new_st;

    // Check back-pressure on token_out before emitting
    if (se.emit && p->token_out.has_data) {
        PMU_PRINTF(PMU_PREFIX "store_next: token_out occupied, stalling\n", PMU_COORDS(p));
        return;
    }

    // Store tile
    if (loc_is_local(&loc, p->x, p->y)) {
        // Check all output paths BEFORE writing any state
        OptStorageLocation prev = PMU_GET(p, last_written);
        if (IS_SOME(prev)) {
            StorageLocation pv = UNWRAP(prev);
            bool need_remote_upd = !loc_eq(pv, loc)
                && !(pv.set == loc.set && pv.kind == loc.kind
                     && pv.x == loc.x && pv.y == loc.y)
                && !loc_is_local(&pv, p->x, p->y);
            if (need_remote_upd) {
                int dir = routing_direction(p->x, p->y, pv.x, pv.y);
                if (dir == DIR_NONE || fifo_full(&p->out_upd[dir])) {
                    PMU_PRINTF(PMU_PREFIX "store_next: out_upd full (local path), stalling\n",
                               PMU_COORDS(p));
                    return;
                }
            }
        }

        // All guards passed -- now write state
        if (loc.kind == LOC_ONCHIP) {
            p->mem[loc.set][loc.idx] = tt;
            p->next_kind[loc.set][loc.idx] = NEXT_NONE;
        } else {
            p->offchip.mem[loc.set][loc.idx] = tt;
            p->offchip.next_kind[loc.set][loc.idx] = NEXT_NONE;
        }

        // Create chain link from previous frame
        if (IS_SOME(prev)) {
            StorageLocation pv = UNWRAP(prev);
            if (loc_eq(pv, loc)) {
                // same location -- shouldn't happen
            } else if (pv.set == loc.set && pv.kind == loc.kind
                       && pv.x == loc.x && pv.y == loc.y) {
                pmu_stage_link(p, pv, loc, NEXT_FRAME);
            } else if (loc_is_local(&pv, p->x, p->y)) {
                pmu_stage_link(p, pv, loc, NEXT_SET);
            } else {
                int dir = routing_direction(p->x, p->y, pv.x, pv.y);
                fifo_enq(&p->out_upd[dir],
                         msg_upd_next(p->x, p->y, pv, loc, pv.x, pv.y));
            }
        }
        p->stats.tiles_stored++;
        PMU_PRINTF(PMU_PREFIX "store_next: stored tile at (%u,%u,s%u,i%u) st=%d emit=%d\n",
                   PMU_COORDS(p), loc.x, loc.y, loc.set, loc.idx, se.new_st.st, se.emit);
    } else {
        // Remote store via NoC -- check ALL output paths before writing any state
        // Also stall if noc_out was already written this tick (epoch check)
        if (fifo_full(&p->noc_out) || p->noc_out.last_write_epoch == fifo_epoch_v2) {
            PMU_PRINTF(PMU_PREFIX "store_next: noc_out busy, stalling\n", PMU_COORDS(p));
            return;
        }
        OptStorageLocation prev = PMU_GET(p, last_written);
        bool need_remote_upd = false;
        int upd_dir = DIR_NONE;
        if (IS_SOME(prev)) {
            StorageLocation pv = UNWRAP(prev);
            if ((pv.x != loc.x || pv.y != loc.y || pv.set != loc.set)
                && !loc_is_local(&pv, p->x, p->y)) {
                need_remote_upd = true;
                upd_dir = routing_direction(p->x, p->y, pv.x, pv.y);
                if (upd_dir == DIR_NONE || fifo_full(&p->out_upd[upd_dir])) {
                    PMU_PRINTF(PMU_PREFIX "store_next: out_upd full, stalling\n",
                               PMU_COORDS(p));
                    return;
                }
            }
        }

        // All guards passed -- write state
        if (IS_SOME(prev)) {
            StorageLocation pv = UNWRAP(prev);
            if (pv.x != loc.x || pv.y != loc.y || pv.set != loc.set) {
                if (need_remote_upd) {
                    fifo_enq(&p->out_upd[upd_dir],
                             msg_upd_next(p->x, p->y, pv, loc, pv.x, pv.y));
                } else {
                    pmu_stage_link(p, pv, loc, NEXT_SET);
                }
            }
        }
        fifo_enq(&p->noc_out,
                 msg_store(p->x, p->y, loc, tt, NONE(OptStorageLocation), loc.x, loc.y));
        p->stats.tiles_stored++;
        PMU_PRINTF(PMU_PREFIX "store_next: sent MSG_STORE to (%u,%u) set=%u idx=%u\n",
                   PMU_COORDS(p), loc.x, loc.y, loc.set, loc.idx);
    }

    // Track HEAD: determine the head location for this stream
    StorageLocation cur_head;
    bool had_head = IS_SOME(PMU_GET(p, head));
    if (had_head) {
        cur_head = UNWRAP(PMU_GET(p, head));
    } else {
        cur_head = loc;
    }

    // Advance next_free
    uint16_t frps = (loc.kind == LOC_OFFCHIP) ? OFFCHIP_FRPS : FRPS;
    if (se.emit) {
        // End of stream: emit token, clear state for next stream
        PMU_SET(p, pending_token_out, SOME(OptTokenOut, ((TokenOut){ cur_head, se.new_st })));
        if (had_head)
            PMU_SET(p, head, NONE(OptStorageLocation));
        // head stays None if it was None (single-tile stream)
        PMU_SET(p, last_written, NONE(OptStorageLocation));
        WIRE_SET(p, next_free, NONE(OptStorageLocation));
        p->stats.tokens_emitted++;
        PMU_PRINTF(PMU_PREFIX "store_next: emitting token head=(%u,%u,s%u,i%u) st=%d\n",
                   PMU_COORDS(p), cur_head.x, cur_head.y, cur_head.set, cur_head.idx, se.new_st.st);
    } else {
        // Non-emit: set head if first tile, advance cursor
        if (!had_head)
            PMU_SET(p, head, SOME(OptStorageLocation, loc));
        PMU_SET(p, last_written, SOME(OptStorageLocation, loc));
        if (loc.idx + 1 >= frps) {
            WIRE_SET(p, next_free, NONE(OptStorageLocation));
        } else {
            StorageLocation next_loc = make_loc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
            WIRE_SET(p, next_free, SOME(OptStorageLocation, next_loc));
        }
    }

    p->staged_data.has_data = false;
}

// ---------------------------------------------------------------------------
// Phase 8: issue_load
// ---------------------------------------------------------------------------
static void ph_issue_load(PMU* p) {
    // Accept a staged token as the new load target
    if (p->staged_token.has_token && IS_NONE(PMU_GET(p, next_pending_load))) {
        PMU_SET(p, next_pending_load, SOME(OptStorageLocation, p->staged_token.head));
        PMU_SET(p, input_token_st, p->staged_token.st);
        PMU_SET(p, input_token_dealloc, p->staged_token.dealloc);
        p->staged_token.has_token = false;
    }

    OptStorageLocation npl = PMU_GET(p, next_pending_load);
    if (IS_NONE(npl) || PMU_GET(p, load_issued)) return;

    StorageLocation loc = UNWRAP(npl);

    if (loc_is_local(&loc, p->x, p->y)) {
        // Local load
        if (loc.kind == LOC_ONCHIP) {
            if (is_chain_pending(p, loc)) {
                PMU_PRINTF(PMU_PREFIX "issue_load: local PENDING at set=%u idx=%u, stalling\n",
                           PMU_COORDS(p), loc.set, loc.idx);
                return;
            }
            if (lbuf_full(&p->load_buf)) return;

            TaggedTile tt = p->mem[loc.set][loc.idx];
            NextKind nk = p->next_kind[loc.set][loc.idx];
            OptStorageLocation nxt = NONE(OptStorageLocation);
            if (nk == NEXT_FRAME)
                nxt = SOME(OptStorageLocation,
                           make_loc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1));
            else if (nk == NEXT_SET)
                nxt = SOME(OptStorageLocation, p->next_ptr[loc.set]);

            // Reconstruct stop token at tail
            if (nk == NEXT_NONE)
                tt.st = (StopToken){ (int8_t)(p->rank + PMU_GET(p, input_token_st).st) };

            LoadBufEntry entry = {
                .data    = tt,
                .loc     = loc,
                .next    = nxt,
                .epoch   = p->epoch,
                .dealloc = PMU_GET(p, input_token_dealloc),
            };
            lbuf_enq(&p->load_buf, entry);

            if (IS_SOME(nxt))
                PMU_SET(p, next_pending_load, nxt);
            else
                PMU_SET(p, load_issued, true);

            PMU_PRINTF(PMU_PREFIX "issue_load: local read set=%u idx=%u tail=%d\n",
                       PMU_COORDS(p), loc.set, loc.idx, nk == NEXT_NONE);
        } else {
            // Off-chip with latency pipeline
            if (!p->offchip.read_active) {
                p->offchip.read_active = true;
                p->offchip.read_latency_remaining = OFFCHIP_LATENCY;
                p->offchip.read_loc = loc;
                p->offchip.read_epoch = p->epoch;
                p->offchip.read_dealloc = PMU_GET(p, input_token_dealloc);
                p->offchip.read_input_st = PMU_GET(p, input_token_st);
                PMU_SET(p, load_issued, true);
            }
        }
    } else {
        // Remote load via TransitLink MSG_REQ_LOAD
        int dir = routing_direction(p->x, p->y, loc.x, loc.y);
        if (dir != DIR_NONE && !fifo_full(&p->out_req_data[dir])) {
            fifo_enq(&p->out_req_data[dir],
                     msg_req_load(p->x, p->y, loc,
                                  PMU_GET(p, input_token_dealloc),
                                  PMU_GET(p, input_token_st),
                                  p->epoch, loc.x, loc.y));
            PMU_SET(p, load_issued, true);
            PMU_PRINTF(PMU_PREFIX "issue_load: sent MSG_REQ_LOAD to (%u,%u) set=%u idx=%u\n",
                       PMU_COORDS(p), loc.x, loc.y, loc.set, loc.idx);
        }
    }
}

// ---------------------------------------------------------------------------
// Phase 9: handle_load_response (load buffer filled by noc_in in phase 5)
//          + off-chip pipeline tick
// ---------------------------------------------------------------------------
static void ph_handle_load_response(PMU* p) {
    // Off-chip pipeline
    if (p->offchip.read_active) {
        if (p->offchip.read_epoch < p->epoch) {
            p->offchip.read_active = false;
            p->stats.stale_discards++;
            PMU_PRINTF(PMU_PREFIX "offchip: discarded stale read\n", PMU_COORDS(p));
            return;
        }
        if (p->offchip.read_latency_remaining > 0) {
            p->offchip.read_latency_remaining--;
            return;
        }
        if (lbuf_full(&p->load_buf)) return;

        StorageLocation loc = p->offchip.read_loc;
        TaggedTile tt = p->offchip.mem[loc.set][loc.idx];
        NextKind nk = p->offchip.next_kind[loc.set][loc.idx];
        OptStorageLocation nxt = NONE(OptStorageLocation);

        if (nk == NEXT_FRAME)
            nxt = SOME(OptStorageLocation,
                       make_loc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1));
        else if (nk == NEXT_SET)
            nxt = SOME(OptStorageLocation, p->offchip.next_ptr[loc.set]);

        if (nk == NEXT_NONE)
            tt.st = (StopToken){ (int8_t)(p->rank + p->offchip.read_input_st.st) };

        LoadBufEntry entry = {
            .data    = tt,
            .loc     = loc,
            .next    = nxt,
            .epoch   = p->offchip.read_epoch,
            .dealloc = p->offchip.read_dealloc,
        };
        lbuf_enq(&p->load_buf, entry);

        if (IS_SOME(nxt)) {
            StorageLocation next_loc = UNWRAP(nxt);
            if (next_loc.kind == LOC_OFFCHIP && loc_is_local(&next_loc, p->x, p->y)) {
                p->offchip.read_loc = next_loc;
                p->offchip.read_latency_remaining = OFFCHIP_LATENCY;
            } else {
                p->offchip.read_active = false;
                PMU_SET(p, next_pending_load, nxt);
                PMU_SET(p, load_issued, false);
            }
        } else {
            p->offchip.read_active = false;
        }

        PMU_PRINTF(PMU_PREFIX "offchip: read set=%u idx=%u tail=%d\n",
                   PMU_COORDS(p), loc.set, loc.idx, nk == NEXT_NONE);
    }

    // MSG_LOAD continuation is handled in ph_handle_noc_in when the response
    // is first enqueued, not here. This avoids re-processing the same entry
    // on subsequent ticks when data_out hasn't been acked yet.
}

// ---------------------------------------------------------------------------
// Phase 10: present_outputs -- THE ONLY place that writes data_out/token_out
// ---------------------------------------------------------------------------
static void ph_present_outputs(PMU* p) {
    // Present data from load buffer
    if (!p->data_out.has_data) {
        LoadBufEntry e;
        if (lbuf_peek(&p->load_buf, &e) && e.epoch == p->epoch) {
            p->data_out.has_data = true;
            p->data_out.accepted = false;
            p->data_out.payload = (CPortMsg){
                .tag = 0, // C_DATA
                .st = (int32_t)e.data.st.st,
                .tile = e.data.t,
                .loc_bits = 0,
                .dealloc = 0,
            };
            PMU_PRINTF(PMU_PREFIX "present_outputs: presenting data_out st=%d\n",
                       PMU_COORDS(p), e.data.st.st);
        }
    }

    // Present token
    if (!p->token_out.has_data && IS_SOME(PMU_GET(p, pending_token_out))) {
        TokenOut tok = UNWRAP(PMU_GET(p, pending_token_out));
        p->token_out.has_data = true;
        p->token_out.accepted = false;
        p->token_out.payload = (CPortMsg){
            .tag = 1, // C_TOKEN
            .loc_bits = pack_loc(tok.head),
            .st = (int32_t)tok.st.st,
            .dealloc = 1,
            .tile = {0},
        };
        PMU_SET(p, pending_token_out, NONE(OptTokenOut));
        PMU_PRINTF(PMU_PREFIX "present_outputs: presenting token_out head=(%u,%u,s%u,i%u)\n",
                   PMU_COORDS(p), tok.head.x, tok.head.y, tok.head.set, tok.head.idx);
    }
}

// ---------------------------------------------------------------------------
// Begin tick: zero write buffers
// ---------------------------------------------------------------------------
static void pmu_begin_tick(PMU* p) {
    memset(&p->next, 0, sizeof(PMURegs));
    memset(&p->mask, 0, sizeof(PMUMask));
    memset(&p->wires, 0, sizeof(PMUWires));
    memset(&p->wire_valid, 0, sizeof(PMUWireValid));
    p->upd_buf.n = 0;

    // Initialize wires from cur
    p->wires.next_free = p->cur.next_free;
    p->wire_valid.next_free_valid = false;
    p->wires.space_req_in_flight = p->cur.space_req_in_flight;
    p->wire_valid.space_req_in_flight_valid = false;
    p->wires.num_space_reqs = p->cur.num_space_reqs;
    p->wire_valid.num_space_reqs_valid = false;
}

// ---------------------------------------------------------------------------
// Apply staged metadata writes (called during commit)
// ---------------------------------------------------------------------------
void pmu_apply_meta(PMU* p) {
    for (int i = 0; i < p->upd_buf.n; ++i) {
        LinkUpd* u = &p->upd_buf.buf[i];
        StorageLocation prev = u->prev;

        if (prev.kind == LOC_OFFCHIP) {
            p->offchip.next_kind[prev.set][prev.idx] = u->kind;
            if (u->kind == NEXT_SET)
                p->offchip.next_ptr[prev.set] = u->next_loc;
        } else {
            p->next_kind[prev.set][prev.idx] = u->kind;
            if (u->kind == NEXT_SET)
                p->next_ptr[prev.set] = u->next_loc;
        }
    }
    p->upd_buf.n = 0;
}

// ---------------------------------------------------------------------------
// Apply register writes (called during commit)
// ---------------------------------------------------------------------------
void pmu_apply_regs(PMU* p) {
    #define X(T, F) if (p->mask.F##_set) p->cur.F = p->next.F;
    PMU_REG_FIELDS(X)
    #undef X

    // Apply wire overrides to registers they shadow
    if (p->wire_valid.next_free_valid)
        p->cur.next_free = p->wires.next_free;
    if (p->wire_valid.space_req_in_flight_valid)
        p->cur.space_req_in_flight = p->wires.space_req_in_flight;
    if (p->wire_valid.num_space_reqs_valid)
        p->cur.num_space_reqs = p->wires.num_space_reqs;

    // Wire-port flags are NOT cleared here.
    // data_in.accepted persists until BSV calls c_pmu_attach_data again.
    // token_in.accepted persists until BSV calls c_pmu_attach_token again.
    // accept_inputs checks !accepted to avoid re-consuming.
}

// ---------------------------------------------------------------------------
// Main tick entry point
// ---------------------------------------------------------------------------
void pmu_tick(PMU* p) {
    pmu_begin_tick(p);

    // Drain deferred remote dealloc from previous tick
    if (p->pending_remote_dealloc) {
        int dir = routing_direction(p->x, p->y,
                                    p->pending_dealloc_msg.target_x,
                                    p->pending_dealloc_msg.target_y);
        if (dir != DIR_NONE && !fifo_full(&p->out_dealloc[dir])) {
            fifo_enq(&p->out_dealloc[dir], p->pending_dealloc_msg);
            p->pending_remote_dealloc = false;
        }
    }

    ph_accept_inputs(p);          // 1. read data_in/token_in -> staging
    ph_check_ack(p);              // 2. process BSV acks
    ph_drain_stale_loads(p);      // 3. discard stale load buffer entries
    ph_handle_transit_in(p);      // 4. control messages from neighbors
    ph_handle_noc_in(p);          // 5. tile messages from NoC
    ph_find_next_free(p);         // 6. allocate or request space
    ph_handle_space_responses(p); // 6b. process space responses
    ph_handle_space_requests(p);  // 6c. handle incoming space requests
    ph_store_next(p);             // 7. store tile from staging
    ph_issue_load(p);             // 8. dispatch load requests
    ph_handle_load_response(p);   // 9. offchip pipeline + MSG_LOAD continuation
    ph_present_outputs(p);        // 10. drain to data_out/token_out

    p->cycle++;
}
