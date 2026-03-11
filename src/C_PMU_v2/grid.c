// grid.c -- BDPI entry points, Grid lifecycle, TransitLink pumping
#include "grid.h"
#include <stdlib.h>
#include <string.h>

uint32_t fifo_epoch_v2 = 0;

static Grid* G = NULL;
static int G_width = 0, G_height = 0;

// ---------------------------------------------------------------------------
// Grid initialization
// ---------------------------------------------------------------------------
void grid_init(Grid* g, int w, int h) {
    for (int x = 0; x < w; ++x) {
        for (int y = 0; y < h; ++y) {
            pmu_init_v2(&g->pmu[x][y], (uint16_t)x, (uint16_t)y, 1);

            for (int d = 0; d < DIRS; ++d) {
                fifo_init(&g->transit[x][y][d].req_space);
                fifo_init(&g->transit[x][y][d].rsp_space);
                fifo_init(&g->transit[x][y][d].req_data);
                fifo_init(&g->transit[x][y][d].dealloc);
                fifo_init(&g->transit[x][y][d].upd);
            }

            PMU* p = &g->pmu[x][y];
            p->has_nb[DIR_N] = (y + 1 < h);
            p->has_nb[DIR_S] = (y > 0);
            p->has_nb[DIR_E] = (x + 1 < w);
            p->has_nb[DIR_W] = (x > 0);
        }
    }
}

// ---------------------------------------------------------------------------
// Neighbor lookup
// ---------------------------------------------------------------------------
static inline PMU* get_neighbor(Grid* g, int x, int y, int d) {
    switch (d) {
        case DIR_N: return (y + 1 < G_height) ? &g->pmu[x][y + 1] : NULL;
        case DIR_S: return (y > 0)             ? &g->pmu[x][y - 1] : NULL;
        case DIR_E: return (x + 1 < G_width)   ? &g->pmu[x + 1][y] : NULL;
        case DIR_W: return (x > 0)             ? &g->pmu[x - 1][y] : NULL;
        default: return NULL;
    }
}

// ---------------------------------------------------------------------------
// Phase 1: deliver -- pump TransitLink FIFOs into neighbor inboxes
// ---------------------------------------------------------------------------
static void grid_tick_deliver(Grid* g) {
    for (int x = 0; x < G_width; ++x) {
        for (int y = 0; y < G_height; ++y) {
            for (int d = 0; d < DIRS; ++d) {
                PMU* nb = get_neighbor(g, x, y, d);
                if (!nb) continue;
                int od = opposite_dir(d);
                TransitLink* tl = &g->transit[x][y][d];
                fifo_pump(&tl->req_space, &nb->in_req_space[od]);
                fifo_pump(&tl->rsp_space, &nb->in_rsp_space[od]);
                fifo_pump(&tl->req_data,  &nb->in_req_data[od]);
                fifo_pump(&tl->dealloc,   &nb->in_dealloc[od]);
                fifo_pump(&tl->upd,       &nb->in_upd[od]);
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Phase 2: compute -- run each PMU tick
// ---------------------------------------------------------------------------
static void grid_tick_compute(Grid* g) {
    for (int x = 0; x < G_width; ++x)
        for (int y = 0; y < G_height; ++y)
            pmu_tick(&g->pmu[x][y]);
}

// ---------------------------------------------------------------------------
// Phase 3: commit -- apply metadata, apply registers, pump outboxes to transit
// ---------------------------------------------------------------------------
static void grid_tick_commit(Grid* g) {
    for (int x = 0; x < G_width; ++x) {
        for (int y = 0; y < G_height; ++y) {
            PMU* p = &g->pmu[x][y];
            pmu_apply_meta(p);
            pmu_apply_regs(p);

            for (int d = 0; d < DIRS; ++d) {
                if (!p->has_nb[d]) continue;
                TransitLink* tl = &g->transit[x][y][d];
                fifo_pump(&p->out_req_space[d], &tl->req_space);
                fifo_pump(&p->out_rsp_space[d], &tl->rsp_space);
                fifo_pump(&p->out_req_data[d],  &tl->req_data);
                fifo_pump(&p->out_dealloc[d],   &tl->dealloc);
                fifo_pump(&p->out_upd[d],       &tl->upd);
            }
        }
    }
}

// ---------------------------------------------------------------------------
// C-side NoC routing for standalone tests
// Routes messages from each PMU's noc_out to the target PMU's noc_in
// ---------------------------------------------------------------------------
void grid_tick_route_noc(Grid* g) {
    for (int x = 0; x < G_width; ++x) {
        for (int y = 0; y < G_height; ++y) {
            PMU* p = &g->pmu[x][y];
            Message m;
            while (fifo_peek(&p->noc_out, &m)) {
                int tx = m.target_x;
                int ty = m.target_y;
                if (tx >= 0 && tx < G_width && ty >= 0 && ty < G_height) {
                    PMU* target = &g->pmu[tx][ty];
                    if (!fifo_full(&target->noc_in)) {
                        fifo_deq(&p->noc_out, &m);
                        fifo_enq_unchecked(&target->noc_in, m);
                    } else {
                        break;
                    }
                } else {
                    fifo_deq(&p->noc_out, &m);
                }
            }
        }
    }
}

// ===========================================================================
// BDPI entry points (called from BSV)
// ===========================================================================

Grid* c_pmu_get_grid(void) { return G; }

int c_pmu_grid_create(int w, int h) {
    if (G) free(G);
    G = (Grid*)calloc(1, sizeof(Grid));
    if (!G) { fprintf(stderr, "C: c_pmu_grid_create: calloc failed (sizeof(Grid)=%zu)\n", sizeof(Grid)); return -1; }
    G_width = w;
    G_height = h;
    grid_init(G, w, h);
    fifo_epoch_v2 = 0;
    fprintf(stderr, "C: c_pmu_grid_create(%d, %d) sizeof(Grid)=%zu OK\n", w, h, sizeof(Grid));
    return 0;
}

// Bounds check helper
static inline PMU* get_pmu_checked(int x, int y) {
    if (!G) return NULL;
    if (x < 0 || x >= G_width || y < 0 || y >= G_height) {
        fprintf(stderr, "C: PMU(%d,%d) out of bounds (grid %dx%d)\n", x, y, G_width, G_height);
        return NULL;
    }
    return &G->pmu[x][y];
}

// Per-PMU tick (delivers + computes + commits all PMUs)
void c_pmu_tick_compute(void) {
    if (!G) return;
    grid_tick_deliver(G);
    grid_tick_compute(G);
}

void c_pmu_tick_commit(void) {
    if (!G) return;
    grid_tick_commit(G);
}

void c_pmu_tick(void) {
    fifo_epoch_v2++;
}

// ---------------------------------------------------------------------------
// Wire port BDPI: data channel BSV -> C
// ---------------------------------------------------------------------------
int c_pmu_can_put_data(int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return 0;
    return (!p->data_in.has_data || p->data_in.accepted) ? 1 : 0;
}

void c_pmu_attach_data(int x, int y,
                       uint32_t tag, int32_t st,
                       uint64_t loc_bits,
                       uint32_t dealloc, const Tile* tile) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;
    p->data_in.has_data = true;
    p->data_in.accepted = false;
    p->data_in.payload.tag = tag;
    p->data_in.payload.st = st;
    p->data_in.payload.loc_bits = loc_bits;
    p->data_in.payload.dealloc = dealloc;
    if (tile) memcpy(&p->data_in.payload.tile, tile, sizeof(Tile));
}

int c_pmu_data_accepted(int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return 0;
    return p->data_in.accepted ? 1 : 0;
}

// ---------------------------------------------------------------------------
// Wire port BDPI: token channel BSV -> C
// ---------------------------------------------------------------------------
int c_pmu_can_put_token(int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return 0;
    return (!p->token_in.has_data || p->token_in.accepted) ? 1 : 0;
}

void c_pmu_attach_token(int x, int y,
                        uint32_t tag, int32_t st,
                        uint64_t loc_bits, uint32_t dealloc) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;
    p->token_in.has_data = true;
    p->token_in.accepted = false;
    p->token_in.payload.tag = tag;
    p->token_in.payload.st = st;
    p->token_in.payload.loc_bits = loc_bits;
    p->token_in.payload.dealloc = dealloc;
    memset(&p->token_in.payload.tile, 0, sizeof(Tile));
}

int c_pmu_token_accepted(int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return 0;
    return p->token_in.accepted ? 1 : 0;
}

// ---------------------------------------------------------------------------
// Wire port BDPI: data channel C -> BSV
// ---------------------------------------------------------------------------
int c_pmu_has_dataout(int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return 0;
    return p->data_out.has_data ? 1 : 0;
}

void c_pmu_get_dataout(unsigned int* result, int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;
    CPortMsg* pm = &p->data_out.payload;
    result[0] = pm->tag;
    result[1] = (unsigned int)(pm->loc_bits & 0xFFFFFFFF);
    result[2] = (unsigned int)(pm->loc_bits >> 32);
    result[3] = (unsigned int)pm->st;
    result[4] = pm->dealloc;
    memcpy(&result[5], &pm->tile, sizeof(Tile));
}

void c_pmu_ack_dataout(int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;
    p->data_out.accepted = true;
}

// ---------------------------------------------------------------------------
// Wire port BDPI: token channel C -> BSV
// ---------------------------------------------------------------------------
int c_pmu_has_tokenout(int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return 0;
    return p->token_out.has_data ? 1 : 0;
}

void c_pmu_get_tokenout(unsigned int* result, int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;
    CPortMsg* pm = &p->token_out.payload;
    result[0] = pm->tag;
    result[1] = (unsigned int)(pm->loc_bits & 0xFFFFFFFF);
    result[2] = (unsigned int)(pm->loc_bits >> 32);
    result[3] = (unsigned int)pm->st;
    result[4] = pm->dealloc;
}

void c_pmu_deq_tokenout(int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;
    p->token_out.accepted = true;
}

// ---------------------------------------------------------------------------
// NoC BDPI: BSV NoC -> C
// ---------------------------------------------------------------------------
int c_pmu_noc_can_put(int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return 0;
    return !fifo_full(&p->noc_in) ? 1 : 0;
}

void c_pmu_noc_put(int x, int y, const unsigned int* bits) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;
    if (fifo_full(&p->noc_in)) {
        PMU_PRINTF("C: c_pmu_noc_put: FIFO full for PMU(%d,%d)\n", x, y);
        return;
    }

    Message m = {0};
    m.tag         = (MsgTag)bits[0];
    m.origin_x    = (uint16_t)bits[1];
    m.origin_y    = (uint16_t)bits[2];
    m.target_x    = (uint16_t)bits[3];
    m.target_y    = (uint16_t)bits[4];
    m.epoch       = bits[5];

    // For MSG_STORE / MSG_LOAD: unpack location and tile
    m.store_load.loc = unpack_loc(((uint64_t)bits[6]) | ((uint64_t)bits[7] << 32));
    uint64_t next_bits = ((uint64_t)bits[8]) | ((uint64_t)bits[9] << 32);
    m.store_load.next = unpack_opt_loc(next_bits);

    // StopToken
    m.store_load.data.st = (StopToken){ (int8_t)bits[10] };

    // Tile: copy from bits[NOC_CH_HEADER_WORDS_C..]
    memcpy(&m.store_load.data.t, &bits[NOC_CH_HEADER_WORDS_C], sizeof(Tile));

    fifo_enq_unchecked(&p->noc_in, m);
}

// ---------------------------------------------------------------------------
// NoC BDPI: C -> BSV NoC
// ---------------------------------------------------------------------------
int c_pmu_noc_can_get(int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return 0;
    return !fifo_empty(&p->noc_out) ? 1 : 0;
}

void c_pmu_noc_get(unsigned int* result, int x, int y) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;
    Message m;
    if (!fifo_deq(&p->noc_out, &m)) return;

    memset(result, 0, (NOC_CH_HEADER_WORDS_C + sizeof(Tile) / 4) * sizeof(unsigned int));
    result[0] = (uint32_t)m.tag;
    result[1] = m.origin_x;
    result[2] = m.origin_y;
    result[3] = m.target_x;
    result[4] = m.target_y;
    result[5] = m.epoch;

    uint64_t loc_bits = pack_loc(m.store_load.loc);
    result[6] = (uint32_t)(loc_bits & 0xFFFFFFFF);
    result[7] = (uint32_t)(loc_bits >> 32);

    uint64_t next_bits = pack_opt_loc(m.store_load.next);
    result[8] = (uint32_t)(next_bits & 0xFFFFFFFF);
    result[9] = (uint32_t)(next_bits >> 32);

    result[10] = (uint32_t)m.store_load.data.st.st;

    memcpy(&result[NOC_CH_HEADER_WORDS_C], &m.store_load.data.t, sizeof(Tile));
}

// ---------------------------------------------------------------------------
// Reconfigure BDPI
// ---------------------------------------------------------------------------
void c_pmu_reconfigure(unsigned int* result, int x, int y, int rank) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;

    // Save state into result buffer (16 words)
    uint64_t last_wr = pack_opt_loc(p->cur.last_written);
    uint64_t next_pl = pack_opt_loc(p->cur.next_pending_load);
    uint64_t head    = pack_opt_loc(p->cur.head);
    uint64_t nfree   = pack_opt_loc(p->cur.next_free);

    result[0]  = (uint32_t)(last_wr & 0xFFFFFFFF);
    result[1]  = (uint32_t)(last_wr >> 32);
    result[2]  = (uint32_t)(next_pl & 0xFFFFFFFF);
    result[3]  = (uint32_t)(next_pl >> 32);
    result[4]  = (uint32_t)(head & 0xFFFFFFFF);
    result[5]  = (uint32_t)(head >> 32);
    result[6]  = (uint32_t)(nfree & 0xFFFFFFFF);
    result[7]  = (uint32_t)(nfree >> 32);
    result[8]  = p->rank;
    result[9]  = (uint32_t)p->cur.input_token_st.st;
    result[10] = p->cur.input_token_dealloc ? 1 : 0;
    result[11] = p->epoch;

    // Increment epoch, clear load state
    p->epoch++;
    p->cur.next_pending_load = NONE(OptStorageLocation);
    p->cur.load_issued = false;
    p->offchip.read_active = false;

    // Clear output wire ports -- stale data/tokens from old epoch must not
    // block new streams. pending_token_out is saved in the result above.
    p->data_out.has_data  = false;
    p->data_out.accepted  = false;
    p->token_out.has_data = false;
    p->token_out.accepted = false;

    // Clear input wire ports -- BSV will re-attach after reconfigure
    p->data_in.has_data  = false;
    p->data_in.accepted  = false;
    p->token_in.has_data = false;
    p->token_in.accepted = false;

    // Clear staging
    p->staged_data.has_data   = false;
    p->staged_token.has_token = false;

    // Clear pending dealloc
    p->pending_remote_dealloc = false;

    // Clear load buffer (stale entries)
    lbuf_init(&p->load_buf);

    // Set new rank
    p->rank = (uint32_t)rank;

    // Flush stale inter-PMU messages
    for (int d = 0; d < DIRS; ++d) {
        fifo_discard_from(&p->in_req_data[d], (uint16_t)x, (uint16_t)y);
        fifo_discard_from(&p->in_dealloc[d], (uint16_t)x, (uint16_t)y);
        fifo_discard_from(&p->in_upd[d], (uint16_t)x, (uint16_t)y);
    }

    PMU_PRINTF("C: c_pmu_reconfigure(%d,%d) epoch now %u rank=%d\n", x, y, p->epoch, rank);
}

void c_pmu_restore(int x, int y, const unsigned int* state) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;

    uint64_t last_wr = ((uint64_t)state[0]) | ((uint64_t)state[1] << 32);
    uint64_t next_pl = ((uint64_t)state[2]) | ((uint64_t)state[3] << 32);
    uint64_t head    = ((uint64_t)state[4]) | ((uint64_t)state[5] << 32);
    uint64_t nfree   = ((uint64_t)state[6]) | ((uint64_t)state[7] << 32);

    p->cur.last_written      = unpack_opt_loc(last_wr);
    p->cur.next_pending_load = unpack_opt_loc(next_pl);
    p->cur.head              = unpack_opt_loc(head);
    p->cur.next_free         = unpack_opt_loc(nfree);
    p->rank                  = state[8];
    p->cur.input_token_st    = (StopToken){ (int8_t)state[9] };
    p->cur.input_token_dealloc = (state[10] != 0);

    PMU_PRINTF("C: c_pmu_restore(%d,%d) rank=%u\n", x, y, p->rank);
}

void c_pmu_set_rank(int x, int y, int rank) {
    PMU* p = get_pmu_checked(x, y);
    if (!p) return;
    p->rank = (uint32_t)rank;
    PMU_PRINTF("C: c_pmu_set_rank(%d,%d) = %d\n", x, y, rank);
}
