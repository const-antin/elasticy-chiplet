// pmu.c (core idea) ------------------------------------------
#include "pmu.h"
#include <string.h>

static inline int neigh_idx(Coords self, Coords other) {
    if (other.y==self.y-1 && other.x==self.x) return N;
    if (other.y==self.y+1 && other.x==self.x) return S;
    if (other.x==self.x-1 && other.y==self.y) return W;
    if (other.x==self.x+1 && other.y==self.y) return E;
    return -1; // self
}
int opposite_dir(int d) {
    switch(d) {
        case N: return S;
        case S: return N; 
        case W: return E;
        case E: return W;
        default: return -1;
    }
}

typedef struct { StopToken new_st; bool emit; } StopEval;
static inline StopEval processStopToken(StopToken st, StopToken rank) {
    if (st.st >= rank.st) return (StopEval) { (StopToken) { st.st - rank.st }, true };
    return (StopEval) { st, false };
}

void pmu_init(PMU* p, Coords c, StopToken rank, ArbitrationPolicy a, SpacePolicy s) {
    memset(p,0,sizeof(*p));
    p->coords=c; p->rank=rank; p->arb=a; p->space=s;
    for (int d=0; d<DIRS; ++d) { fifo_init(&p->in_req_space[d]); fifo_init(&p->in_rsp_space[d]);
        fifo_init(&p->in_data[d]); fifo_init(&p->in_dealloc[d]); fifo_init(&p->in_upd[d]);
        fifo_init(&p->out_req_space[d]); fifo_init(&p->out_rsp_space[d]);
        fifo_init(&p->out_data[d]); fifo_init(&p->out_dealloc[d]); fifo_init(&p->out_upd[d]);
    }
    fifo_init(&p->data_in); fifo_init(&p->token_in);
    fifo_init(&p->data_out); fifo_init(&p->token_out);
    for (int i=0;i<MAX_ENTRIES;++i) { p->first_valid[i]=false; p->token_complete[i]=false; }
    for (int s = 0; s < SETS; ++s) p->set_free[s] = true;
    p->prev = (StorageAddr) {0, 0, p->coords};
    p->loading_for_neighbor = false;
}

//
// Phase helpers: each reads ONLY inbox + state, enqueues to outboxes,
// and sets next-state flags. No neighbor’s inbox is touched directly.
//
static void ph_receive_space_responses(PMU* p) {
    // Drain any in_rsp_space[*]; pick first YES as next_free; defer others as deallocs
    for (int d=0; d<DIRS; ++d) {
        Message m;
        while (fifo_peek(&p->in_rsp_space[d], &m)) {
            if (m.tag!=MSG_RSP_SPACE_YES && m.tag!=MSG_RSP_SPACE_NO) break; // error
            fifo_deq(&p->in_rsp_space[d], &m);
            p->num_space_rsps++;
            if (m.tag==MSG_RSP_SPACE_YES && !p->have_next_free) {
                printf("PMU %d,%d received space YES from dir %d at cycle %d\n", p->coords.x, p->coords.y, d, p->cycle);
                p->have_next_free=true; p->next_free = (StorageAddr) { m.loc.set, 0, m.loc.coords };
            } else if (m.tag==MSG_RSP_SPACE_YES) {
                // extra YES → return as dealloc to sender later
                printf("PMU %d,%d received extra space YES from dir %d at cycle %d, will dealloc\n", p->coords.x, p->coords.y, d, p->cycle);
                fifo_enq(&p->out_dealloc[d], (Message) { .tag=MSG_DEALLOC, .loc=m.loc });
            }
        }
    }
    if (p->num_space_rsps && p->num_space_rsps==p->num_space_reqs) {
        p->space_req_in_flight=false; p->num_space_rsps=0; p->num_space_reqs=0;
    }
}

static void ph_allocate_or_request_space(PMU* p) {
    if (!p->have_next_free && !p->space_req_in_flight) {
        uint16_t set;
        if (p->space.alloc_set(p->space.ctx, &set)) {
            printf("[PMU %d,%d] Found space\n", p->coords.x, p->coords.y);
            p->have_next_free = true;
            p->next_free = (StorageAddr) {set, 0, p->coords};
        }
        else {
            // fan out requests (respect RR / topology policy if you want)
            printf("PMU %d,%d requesting space\n", p->coords.x, p->coords.y);
            bool sent=false;
            for (int i=0;i<DIRS;++i) {
                if (!p->has_nb[i]) continue;
                if (!fifo_full(&p->out_req_space[i])) { fifo_enq(&p->out_req_space[i], (Message) { .tag=MSG_REQ_SPACE }); sent=true; p->num_space_reqs++; }
            }
            p->space_req_in_flight = sent;
            if (sent) p->rr_space=(p->rr_space+1)%DIRS;
        }
    }
}

static void ph_send_deallocs(PMU* p) { /* already staged in out_dealloc by other phases */ (void)p; }

static void ph_store_from_self_or_neighbor(PMU* p) {
    // Priority: local data in first, then neighbor STORE messages (FIFO order per dir)
    // 1) local STORE (from data_in)
    Message m;
    //   printf("[PMU %d,%d] ph_store_from_self_or_neighbor at cycle %d, has next_free %d, space_req_in_flight %d\n", p->coords.x, p->coords.y, p->cycle, p->have_next_free, p->space_req_in_flight);
    if (p->have_next_free && fifo_peek(&p->data_in,&m) && m.tag==MSG_DATA) {
        StopEval se = processStopToken(m.data.st, p->rank);
        if (se.emit && fifo_full(&p->token_out)) return;
        printf("[PMU %d,%d] Storing incoming data at cycle %d, has stop token %u\n", p->coords.x, p->coords.y, p->cycle, ST_VAL(m.data.st));
        fifo_deq(&p->data_in,&m);
        StorageAddr loc = p->next_free;
        if (!coords_eq(&loc.coords, &p->coords)) {
            fifo_enq(&p->out_data[neigh_idx(p->coords, loc.coords)], (Message) { .tag=MSG_STORE, .dw={ .data={ .t=m.data.t, .st=m.data.st }, .loc=loc, .has_next=false } });
            printf("[PMU %d,%d] next_free (%u,%u), %u,%u not local!\n", p->coords.x, p->coords.y, loc.coords.x, loc.coords.y, loc.set, loc.frame);
        } else {
            printf("[PMU %d,%d] next_free (%u,%u), %u,%u is local!\n", p->coords.x, p->coords.y, loc.coords.x, loc.coords.y, loc.set, loc.frame);
            p->mem[loc.set][loc.frame] = (TaggedTile) { .t=m.data.t, .st=m.data.st };
        }
        if (!p->first_valid[p->token_counter]) {
            p->first_valid[p->token_counter]=true; p->first_entry[p->token_counter]=loc;
        } else {
            if (coords_eq(&p->prev.coords, &p->coords) && !storage_addr_eq(&loc, &p->prev)) {
                printf("[PMU %d,%d] Updating prev (%u,%u),%u, %u to point to (%u,%u),%u, %u\n", p->coords.x, p->coords.y, p->prev.coords.x, p->prev.coords.y, p->prev.set, p->prev.frame, loc.coords.x, loc.coords.y, loc.set, loc.frame);
                p->next_valid[p->prev.set][p->prev.frame]=true; p->next_ptr[p->prev.set][p->prev.frame]=loc;
            } 
            if (!coords_eq(&p->prev.coords, &p->coords) && p->prev.frame == FRPS - 1) {
                printf("[PMU %d,%d] Sending UPD_NEXT to neighbor (%u,%u),%u,%u to point to (%u,%u),%u,%u\n", p->coords.x, p->coords.y, p->prev.coords.x, p->prev.coords.y, p->prev.set, p->prev.frame, loc.coords.x, loc.coords.y, loc.set, loc.frame);
                fifo_enq(&p->out_upd[neigh_idx(p->coords, p->prev.coords)], (Message) { .tag=MSG_UPD_NEXT, .upd={ .prev=p->prev, .next=loc } });
            }
        }
        p->prev = loc;
        if (se.emit) {
            printf("[PMU %d,%d] Emitting token %u at cycle %d\n", p->coords.x, p->coords.y, p->token_counter, p->cycle);
            p->token_complete[p->token_counter] = true;
            fifo_enq(&p->token_out, (Message) {.tag = MSG_TOKEN, .tk  = { .id = p->token_counter, .deallocate = true, .st = se.new_st }});
            p->token_counter++;
        }
        // advance frame or release set
        bool full = ((loc.frame+1)>=FRPS || se.emit);
        if (full) { p->have_next_free=false; } else { p->next_free.frame++; }
    }

    // 2) neighbor STORE
    for (int i=0;i<DIRS;++i) {
        int d=(p->rr_store+i)%DIRS;
        Message m;
        if (fifo_peek(&p->in_data[d], &m) && m.tag==MSG_STORE && !p->space_req_in_flight) {
            printf("[PMU %d,%d] Store for neighbor data from dir %d at cycle %d\n", p->coords.x, p->coords.y, d, p->cycle);
            fifo_deq(&p->in_data[d], &m);
            StorageAddr loc=m.dw.loc;
            p->mem[loc.set][loc.frame] = m.dw.data;
            // update next_ptr
            p->next_valid[loc.set][loc.frame]=false;
            if (loc.frame>0) {
                StorageAddr prev=(StorageAddr) {loc.set,(uint16_t)(loc.frame-1),loc.coords};
                p->next_valid[prev.set][prev.frame]=true; p->next_ptr[prev.set][prev.frame]=loc;
            }
            p->rr_store=(d+1)%DIRS;
            return;
        }
    }
}

static void ph_update_metadata(PMU* p) { /* e.g., usage counters, token_complete bits, first_entry[] setup */ }

static void ph_recv_space_request_and_respond(PMU* p) {
    // drain incoming space requests and respond using policy
    for (int i=0;i<DIRS;++i) {
        Message m;
        while (fifo_peek(&p->in_req_space[i], &m) && m.tag==MSG_REQ_SPACE) {
            fifo_deq(&p->in_req_space[i], &m);
            Message m2;
            if ((fifo_peek(&p->data_in,&m2) && m2.tag==MSG_DATA) || (p->have_next_free && p->next_free.frame != 0)) {
                fifo_enq(&p->out_rsp_space[i], (Message) { .tag=MSG_RSP_SPACE_NO });
            } else if (p->have_next_free && coords_eq(&p->next_free.coords, &p->coords)) {
                fifo_enq(&p->out_rsp_space[i], (Message) { .tag=MSG_RSP_SPACE_YES, .loc=p->next_free });
                p->have_next_free=false;
            } else {
                fifo_enq(&p->out_rsp_space[i], (Message) { .tag=MSG_RSP_SPACE_NO });
            }
        }
    }
}

static void ph_receive_dealloc(PMU* p) {
    for (int d=0; d<DIRS; ++d) {
        Message m;
        while (fifo_peek(&p->in_dealloc[d], &m) && m.tag==MSG_DEALLOC) {
            fifo_deq(&p->in_dealloc[d], &m);
            p->space.free_set(p->space.ctx, m.loc.set);
        }
    }
}

static void ph_load_for_self_or_neighbor(PMU* p) {
    // handle ongoing load requests first
    if (p->load_in_progress && !p->data_req_in_flight) {
        printf("[PMU %d,%d] Continuing load at cycle %d\n", p->coords.x, p->coords.y, p->cycle);
        StorageAddr loc = p->next_load_addr.addr;
        bool deallocate = p->next_load_addr.deallocate;
        if (!coords_eq(&loc.coords, &p->coords)) {
            printf("[PMU %d,%d] Load address (%u,%u), %u,%u not local!\n", p->coords.x, p->coords.y, loc.coords.x, loc.coords.y, loc.set, loc.frame);
            fifo_enq(&p->out_req_data[neigh_idx(p->coords, loc.coords)], (Message) { .tag=MSG_REQ_LOAD, .req={ .loc=loc, .deallocate=deallocate } });
            p->data_req_in_flight = true;
            return;
        }
        if (!p->next_valid[loc.set][loc.frame]) {
            p->load_in_progress = false; // end of chain
        } else {
            p->next_load_addr = (LoadState) { .addr = p->next_ptr[loc.set][loc.frame], .deallocate = deallocate, .st = p->next_load_addr.st, .orig_token = p->next_load_addr.orig_token, .direction = -1 };
        }
        TaggedTile tt = p->mem[loc.set][loc.frame];
        if (deallocate && (loc.frame == FRPS - 1 || !p->next_valid[loc.set][loc.frame])) {
            p->space.free_set(p->space.ctx, loc.set);
        }
        printf("[PMU %d,%d] Emitting data at cycle %d\n", p->coords.x, p->coords.y, p->cycle);
        fifo_enq(&p->data_out, (Message) {.tag = MSG_DATA, .data = {tt.t, tt.st}});
        return;
    }

    // handle incoming load requests second (neighbor wants data)
    bool hasLoadForNeighbor = false;
    StorageAddr loc;
    bool deallocate;
    int direction; 
    if (p->loading_for_neighbor) {
        hasLoadForNeighbor = true;
        loc = p->next_load_for_neighbor.addr;
        deallocate = p->next_load_for_neighbor.deallocate;
        direction = p->next_load_for_neighbor.direction;
    } else {
        for (int i=0;i<DIRS;++i) {
            int d=(p->rr_reqdata+i)%DIRS;
            Message m;
            if (fifo_peek(&p->in_req_data[d], &m) && m.tag==MSG_REQ_LOAD) {
                printf("[PMU %d,%d] Load request from dir %d at cycle %d\n", p->coords.x, p->coords.y, d, p->cycle);
                fifo_deq(&p->in_req_data[d], &m);
                loc=m.req.loc;
                deallocate = m.req.deallocate;
                hasLoadForNeighbor = true;
                direction = d;
            }
        }
    }
    if (hasLoadForNeighbor) {
        DataWithNext dw = { .data=p->mem[loc.set][loc.frame], .loc=loc,
                            .has_next=p->next_valid[loc.set][loc.frame], .next=p->next_ptr[loc.set][loc.frame] };
        fifo_enq(&p->out_data[direction], (Message) { .tag=MSG_LOAD, .dw=dw });

        p->rr_reqdata=(direction+1)%DIRS;
        if (deallocate && (loc.frame == FRPS - 1 || !p->next_valid[loc.set][loc.frame])) {
            p->space.free_set(p->space.ctx, loc.set);
        }
        StorageAddr next = p->next_ptr[loc.set][loc.frame];
        if (p->next_valid[loc.set][loc.frame] && coords_eq(&next.coords, &p->coords)) {
            printf("[PMU %d,%d] Continuing load chain locally to (%u,%u),%u,%u\n", p->coords.x, p->coords.y, next.coords.x, next.coords.y, next.set, next.frame);
            p->loading_for_neighbor = true;
            p->next_load_for_neighbor = (LoadState) { .addr = next, .deallocate = deallocate, .st = {0}, .orig_token = 0, .direction = direction };
        } else {
            p->loading_for_neighbor = false;
        }
        return;
    }
    // then issue our own self load (from token_in) if ready (simplified)
    Message tk;
    if (fifo_peek(&p->token_in, &tk) && tk.tag==MSG_TOKEN) {
        printf("[PMU %d,%d] Processing token %d at cycle %d\n", p->coords.x, p->coords.y, tk.tk.id, p->cycle);
        fifo_deq(&p->token_in,&tk);
        TokID id = tk.tk.id;
        if (p->first_valid[id]) {
            printf("Emitting data for token %d at cycle %d\n", id, p->cycle);
            StorageAddr loc = p->first_entry[id];
            TaggedTile tt = p->mem[loc.set][loc.frame];
            if (p->next_valid[loc.set][loc.frame]) {
                printf("Next is valid, setting up load_in_progress\n");
                p->load_in_progress = true;
                p->next_load_addr = (LoadState) { .addr = p->next_ptr[loc.set][loc.frame], .deallocate = tk.tk.deallocate, .st = tk.tk.st, .orig_token = id, .direction = -1 };
            } else {
                p->load_in_progress = false;
            }
            if (tk.tk.deallocate) {
                p->space.free_set(p->space.ctx, loc.set);
            }
            // send directly to local data_out for first chunk
            fifo_enq(&p->data_out, (Message) { .tag=MSG_DATA, .data={tt.t, tt.st} });
        }
    }
}

static void ph_recv_data_from_neighbor(PMU* p) {
    // consume LOAD replies destined to us, forward to data_out or chain next request
    for (int i=0;i<DIRS;++i) {
        int d=(p->rr_load+i)%DIRS; Message m;
        if (fifo_peek(&p->in_data[d], &m) && (m.tag==MSG_LOAD)) {
            fifo_deq(&p->in_data[d], &m);
            if (!m.dw.has_next) {
                int out_rank = p->rank.st + p->next_load_addr.st.st;
                m.dw.data.st = (StopToken) { out_rank };
            } 
            if (!m.dw.has_next || !coords_eq(&m.dw.next.coords, &m.dw.loc.coords)) { 
                if (!m.dw.has_next) {
                    p->load_in_progress = false;
                    printf("[PMU %d,%d] Load chain ended at cycle %d\n", p->coords.x, p->coords.y, p->cycle);
                }
                p->data_req_in_flight = false;
                printf("[PMU %d,%d] Continuing load chain from original PMU to (%u,%u),%u,%u\n", p->coords.x, p->coords.y, m.dw.next.coords.x, m.dw.next.coords.y, m.dw.next.set, m.dw.next.frame);
            }
            p->next_load_addr = (LoadState) { .addr = m.dw.next, .deallocate = p->next_load_addr.deallocate, .st = p->next_load_addr.st, .orig_token = p->next_load_addr.orig_token, .direction = -1 };
            // emit to local data_out
            fifo_enq(&p->data_out, (Message) { .tag=MSG_DATA, .data={m.dw.data.t, m.dw.data.st} });
            // optional: issue next request if m.dw.has_next
            p->rr_load=(d+1)%DIRS;
            return;
        }
    }
}

static void ph_receive_update_pointer(PMU* p) {
    for (int d=0; d<DIRS; ++d) {
        Message m;
        while (fifo_peek(&p->in_upd[d], &m) && m.tag==MSG_UPD_NEXT) {
            fifo_deq(&p->in_upd[d], &m);
            StorageAddr prev = m.upd.prev;
            StorageAddr next = m.upd.next;
            p->next_valid[prev.set][prev.frame] = true;
            p->next_ptr  [prev.set][prev.frame] = next;
            printf("[PMU %d,%d] Received UPD_NEXT from dir %d to point (%u,%u),%u,%u to (%u,%u),%u,%u at cycle %d\n", p->coords.x, p->coords.y, d, prev.coords.x, prev.coords.y, prev.set, prev.frame, next.coords.x, next.coords.y, next.set, next.frame, p->cycle);
        }
    }
}

static void ph_handle_end_token_data_in(PMU* p) {
    Message m;
    if (fifo_peek(&p->data_in,&m) && m.tag==MSG_END) {
        fifo_deq(&p->data_in,&m);
        printf("[PMU %d,%d] Received END on data_in at cycle %d\n", p->coords.x, p->coords.y, p->cycle);
        fifo_enq(&p->token_out, (Message) { .tag=MSG_END });
    }
}

static void ph_handle_end_token_token_in(PMU* p) {
    Message m;
    if (fifo_peek(&p->token_in,&m) && m.tag==MSG_END && !p->load_in_progress && !p->data_req_in_flight) {
        fifo_deq(&p->token_in,&m);
        printf("[PMU %d,%d] Received END on token_in at cycle %d\n", p->coords.x, p->coords.y, p->cycle);
        fifo_enq(&p->data_out, (Message) { .tag=MSG_END });
    }
}


static void ph_send_data_to_neighbor(PMU* p) { /* all replies already staged in out_data */ }

void pmu_tick_compute(PMU* p) {
  // === Your per-cycle order ===
  ph_receive_update_pointer(p);
  ph_receive_space_responses(p);
  ph_send_deallocs(p);
  ph_allocate_or_request_space(p);
  ph_store_from_self_or_neighbor(p);
  ph_update_metadata(p);
  ph_recv_space_request_and_respond(p);
  ph_receive_dealloc(p);
  ph_load_for_self_or_neighbor(p);
  ph_recv_data_from_neighbor(p);
  ph_send_data_to_neighbor(p);
  ph_handle_end_token_data_in(p);
  ph_handle_end_token_token_in(p);
}

static inline void pump(Fifo* src, Fifo* dst) {
  Message m;
  while (!fifo_empty(src)) {
    if (fifo_full(dst)) break;            // leave remaining for next commit
    fifo_deq(src, &m);
    fifo_enq(dst, m);
  }
}

void pmu_tick_commit(PMU* p, PMU* nb[DIRS]) {
  for (int d = 0; d < DIRS; ++d) {
    PMU* q = nb[d];
    if (!q) continue;                     // edge: no neighbor
    int od = opposite_dir(d);
    if (od < 0 || od >= DIRS) continue;   // bad mapping

    pump(&p->out_req_space[d], &q->in_req_space[od]);
    pump(&p->out_req_data[d], &q->in_req_data[od]);
    pump(&p->out_rsp_space[d], &q->in_rsp_space[od]);
    pump(&p->out_dealloc[d],   &q->in_dealloc[od]);
    pump(&p->out_upd[d],       &q->in_upd[od]);
    pump(&p->out_data[d],      &q->in_data[od]);
  }
  p->cycle++;
}
