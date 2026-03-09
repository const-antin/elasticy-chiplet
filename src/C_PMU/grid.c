// grid.c
#include <stdlib.h>
#include "pmu.h"   // must define NUM_PMUS, PMU, pmu_init/pmu_tick_*
#include "types.h" // must define Coords, DIRS
#include "policy_rr_firstfree.h" // must define make_rr_policy, make_space_first_free
#include <stdint.h>

#pragma pack(push,1)
typedef struct {
  uint32_t tag;          // 0=C_DATA, 1=C_TOKEN, 2=C_END
  uint32_t id;           // when TOKEN
  int32_t  st;           // StopToken
  uint32_t  dealloc;      // when TOKEN (0/1)
  Tile     tile;         // when DATA
} CPortMsg;
#pragma pack(pop)

typedef uint8_t CMsgBits[CMsgBitsWidth]; // 128 + Tile size

static inline void transit_link_init(TransitLink* tl) {
    fifo_init(&tl->req_space);
    fifo_init(&tl->rsp_space);
    fifo_init(&tl->req_data);
    fifo_init(&tl->dealloc);
    fifo_init(&tl->upd);
}

static inline void pump_simple(Fifo* src, Fifo* dst) {
    Message m;
    while (!fifo_empty(src) && !fifo_full(dst)) {
        fifo_deq_impl(src, &m);
        fifo_enq_impl(dst, m);
    }
}

static inline PMU* get_neighbor(Grid* grid, int x, int y, int d) {
    switch (d) {
        case N: return (y > 0)            ? &grid->g[x][y-1] : NULL;
        case S: return (y < NUM_PMUS - 1) ? &grid->g[x][y+1] : NULL;
        case W: return (x > 0)            ? &grid->g[x-1][y] : NULL;
        case E: return (x < NUM_PMUS - 1) ? &grid->g[x+1][y] : NULL;
        default: return NULL;
    }
}

// Opaque API (use these from the test)
static Grid* G_singleton = NULL;
static void grid_display_stats(void);
static int atexit_registered = 0;

Grid* grid_create(void) {
  Grid* grid = (Grid*)malloc(sizeof(Grid));
  if (!grid) return NULL;
  G_singleton = grid;
  if (!atexit_registered) {
    atexit(grid_display_stats);
    atexit_registered = 1;
  }
  for (int x = 0; x < NUM_PMUS; ++x) {
    for (int y = 0; y < NUM_PMUS; ++y) {
        PMU *p = &grid->g[x][y];
        pmu_init(p, (Coords){.x = x, .y = y}, (StopToken){1}, make_rr_policy(), make_space_first_free(p->mems.set_free, SETS));
        p->token_offset = (uint32_t)(y * NUM_PMUS + x) * MAX_ENTRIES;
        p->store_origin_offset = p->token_offset;
        p->mems.has_nb[N] = (y > 0);
        p->mems.has_nb[S] = (y + 1 < NUM_PMUS);
        p->mems.has_nb[W] = (x > 0);
        p->mems.has_nb[E] = (x + 1 < NUM_PMUS);
        for (int d = 0; d < DIRS; ++d)
            transit_link_init(&grid->transit[x][y][d]);
    }
  }
  return grid;
}

void grid_destroy(Grid* grid) { free(grid); }

static inline void grid_check_xy(int x, int y, const char* what) {
  PMU_BOUNDS_CHECK(x >= 0 && x < NUM_PMUS,
                  "%s: x out of bounds: x=%d (valid 0..%d)", what, x, (int)(NUM_PMUS - 1));
  PMU_BOUNDS_CHECK(y >= 0 && y < NUM_PMUS,
                  "%s: y out of bounds: y=%d (valid 0..%d)", what, y, (int)(NUM_PMUS - 1));
}

PMU* grid_get(Grid* grid, int x, int y) {
  grid_check_xy(x, y, "grid_get");
  return &grid->g[x][y];
}

void grid_tick_compute(Grid* grid) {
  for (int x = 0; x < NUM_PMUS; ++x)
    for (int y = 0; y < NUM_PMUS; ++y)
      pmu_tick_compute(&grid->g[x][y]);
}

void grid_tick_deliver(Grid* grid) {
  for (int x = 0; x < NUM_PMUS; ++x) {
    for (int y = 0; y < NUM_PMUS; ++y) {
      for (int d = 0; d < DIRS; ++d) {
        PMU* nb = get_neighbor(grid, x, y, d);
        if (!nb) continue;
        int od = opposite_dir(d);
        TransitLink* tl = &grid->transit[x][y][d];
        pump_simple(&tl->req_space, &nb->ports.in_req_space[od]);
        pump_simple(&tl->rsp_space, &nb->ports.in_rsp_space[od]);
        pump_simple(&tl->req_data,  &nb->ports.in_req_data[od]);
        pump_simple(&tl->dealloc,   &nb->ports.in_dealloc[od]);
        pump_simple(&tl->upd,       &nb->ports.in_upd[od]);
      }
    //   // NOC data: route noc_data_out to target PMU's noc_data_in
    //   Message m;
    //   PMU* src = &grid->g[x][y];
    //   while (fifo_peek(&src->ports.noc_data_out, &m)) {
    //     grid_check_xy(m.target.x, m.target.y, "noc_deliver");
    //     PMU* dst = &grid->g[m.target.x][m.target.y];
    //     if (fifo_full(&dst->ports.noc_data_in)) break;
    //     fifo_deq_impl(&src->ports.noc_data_out, &m);
    //     fifo_enq_impl(&dst->ports.noc_data_in, m);
    //   }
    }
  }
}

void grid_tick_commit(Grid* grid) {
  for (int x = 0; x < NUM_PMUS; ++x) {
    for (int y = 0; y < NUM_PMUS; ++y) {
      pmu_tick_commit(&grid->g[x][y], grid->transit[x][y]);
    }
  }
}

#include <stdint.h>
#include <string.h>

int c_grid_create(int W, int H) {
    PMU_PRINTF("CMsgBits size: %zu bytes\n", sizeof(CMsgBits));
    PMU_PRINTF("CPortMsg size: %zu bytes\n", sizeof(CPortMsg));
    PMU_PRINTF("Tile size: %zu bytes\n", sizeof(Tile));
    PMU_FFLUSH(stdout);
  (void)W; (void)H;                 // NUM_PMUS already fixed in C
  if (!G_singleton) G_singleton = grid_create();
  return 0;
}

static inline PMU* at(int x,int y){ 
    PMU_FFLUSH(stdout);
    
    if (!G_singleton) {
        PMU_PRINTF("C: G_singleton is NULL in at()!\n");
        PMU_FFLUSH(stdout);
        G_singleton = grid_create();
        if (!G_singleton) {
            PMU_PRINTF("C: FATAL - grid_create() failed in at()!\n");
            PMU_FFLUSH(stdout);
            exit(1); // or handle error appropriately
        }
        PMU_PRINTF("C: Successfully created G_singleton in at()\n");
        PMU_FFLUSH(stdout);
        // return NULL;  // This will cause issues, but at least you'll see the error
    }
    grid_check_xy(x, y, "at");
    return grid_get(G_singleton, x, y); 
}

static inline bool addr_eq(StorageAddr a, StorageAddr b) {
    return a.set == b.set && a.frame == b.frame &&
           a.coords.x == b.coords.x && a.coords.y == b.coords.y;
}

static inline bool is_chain_tail_at(StorageAddr loc) {
    PMU* q = at(loc.coords.x, loc.coords.y);
    return !q->mems.next_valid[loc.set][loc.frame];
}

static inline StorageAddr next_in_chain_at(StorageAddr loc) {
    PMU* q = at(loc.coords.x, loc.coords.y);
    if (loc.frame == FRPS - 1)
        return q->mems.next_ptr[loc.set][FRPS - 1];
    return (StorageAddr){ .coords = loc.coords, .set = loc.set,
                          .frame = (int16_t)(loc.frame + 1) };
}

bool c_grid_can_put(int x,int y,int port) {
    // return true;
  grid_check_xy(x, y, "c_grid_can_put");
  PMU* p = at(x,y);
//   PMU_PRINTF("C at x, y, port (%d, %d, %d): c_grid_can_put for port %d returned %d\n", x, y, port, port, (port==0) ? !fifo_full(&p->ports.data_in) : !fifo_full(&p->ports.token_in));
  return (port==0) ? !fifo_full(&p->ports.data_in)
                   : !fifo_full(&p->ports.token_in);
}

// port: 0=data, 1=token  (matches PMU_IFC)
void c_grid_put(int x,int y,int port, const unsigned int* bits) {
    // PMU_PRINTF("c_grid_put to (%d,%d) port %d\n", x, y, port); PMU_FFLUSH(stdout);
    PMU_FFLUSH(stdout);
  Message m; memcpy(&m, bits, sizeof(Message));
  grid_check_xy(x, y, "c_grid_put");
  PMU* p = at(x,y);
  if (port==0) fifo_enq(&p->ports.data_in,  m);
  else         fifo_enq(&p->ports.token_in, m);
}

bool c_grid_can_get(int x,int y,int port) {
  grid_check_xy(x, y, "c_grid_can_get");
  PMU* p = at(x,y);
  return (port==0) ? !fifo_empty(&p->ports.token_out)
                   : !fifo_empty(&p->ports.data_out);
}

unsigned int* c_grid_get(int x,int y,int port) {
  static Message m;                 // BDPI copies result immediately
  grid_check_xy(x, y, "c_grid_get");
  PMU* p = at(x,y);
  if (port==0) fifo_deq(&p->ports.token_out,&m);
  else         fifo_deq(&p->ports.data_out,&m);
  return (unsigned int*)&m;
}

void c_grid_tick_compute(void){
    grid_tick_deliver(G_singleton);
    grid_tick_compute(G_singleton);
}
void c_grid_tick_commit (void){ grid_tick_commit (G_singleton); }
void c_grid_tick(void) {
    fifo_epoch++; 
}

// PUT: bits -> Message
void c_grid_put_bits(int32_t x, int32_t y, int32_t port, uint32_t tag, int8_t st, uint32_t id, uint8_t dealloc, const Tile* tile) {
    CPortMsg pm = {
        .tag = tag,
        .st = st,
        .id = id,
        .dealloc = dealloc,
        .tile = *tile
    };
  grid_check_xy(x, y, "c_grid_put_bits");
  PMU* p = at(x,y);
  Message m; memset(&m, 0, sizeof(m));
//   PMU_PRINTF("C: PMU[%d,%d] c_grid_put_bits fields are: tag=%u st=%d id=%u dealloc=%u\n", x, y, pm.tag, pm.st, pm.id, pm.dealloc); PMU_FFLUSH(stdout);
  switch (pm.tag) {
    case 0: // C_DATA
        // PMU_PRINTF("CASE 0: c_grid_put_bits to (%d,%d) port %d\n", x, y, port); PMU_FFLUSH(stdout);
      m.tag = 0;
      m.data.t  = pm.tile;
      m.data.st = (StopToken){ .st = pm.st };
    //   PMU_PRINTF("C: c_grid_get_bits got STOP TOKEN %u from PMU(%d,%d) at cycle %d\n", pm.st, x, y, p->cycle); PMU_FFLUSH(stdout);
      break;
    case 1: // C_TOKEN
        // PMU_PRINTF("Case 1: c_grid_put_bits to (%d,%d) port %d\n", x, y, port); PMU_FFLUSH(stdout);
      m.tag = 1;
      m.tk.id = pm.id;
      m.tk.deallocate = (pm.dealloc != 0);
      m.tk.st = (StopToken){ .st = pm.st };
      break;
    default: // C_END
        // PMU_PRINTF("Case 2: C: c_grid_put_bits got END message for port %d PMU(%d,%d) at cycle %d\n", port, x, y, p->cycle);
        PMU_FFLUSH(stdout);
        if (fifo_full(port==0 ? &p->ports.data_in : &p->ports.token_in)) {
            PMU_PRINTF("C: WARNING - FIFO full when trying to enqueue END message to port %d PMU(%d,%d) at cycle %d\n", port, x, y, p->cycle);
            PMU_FFLUSH(stdout);
            return; // or handle as needed
        }
      m.tag = 2;
      break;
  }
//     if (port == 0 && !fifo_full(&p->ports.data_in)) {
//     fifo_enq(&p->ports.data_in, m);
//   } else if (port == 1 && !fifo_full(&p->ports.token_in)) {
//     fifo_enq(&p->ports.token_in, m);
//   } 
//   PMU_PRINTF("C grid put bits before return\n");
//   return;
  if (port==0) {
    // PMU_PRINTF("C: Enqueuing DATA message to PMU(%d,%d) at cycle %d\n", x, y, p->cycle); PMU_FFLUSH(stdout);
    fifo_enq(&p->ports.data_in,  m);
  } else         fifo_enq(&p->ports.token_in, m);
}

// GET: Message -> bits
void c_grid_get_bits(unsigned int* resultptr, int x, int y, int port) {
    grid_check_xy(x, y, "c_grid_get_bits");
    PMU* p = at(x,y);
    Message m;
    if (port==0) fifo_deq(&p->ports.token_out,&m);
    else         fifo_deq(&p->ports.data_out, &m);

    // Clear the entire 44-byte (352-bit) buffer
    memset(resultptr, 0, 384);

    switch (m.tag) {
    case MSG_TOKEN:
        PMU_PRINTF("C: TOKEN case - id=%u, dealloc=%u, st=%d\n", 
               m.tk.id, m.tk.deallocate, m.tk.st.st);
               
        // Pack according to BlueSpec struct layout:
        // Bit#(32) tag, StopToken st, Bit#(32) id, Bit#(8) dealloc, Tile tile
        resultptr[0] = 1;                                    // tag = C_TOKEN
        resultptr[1] = m.tk.id;
        resultptr[2] = (unsigned int)(int32_t)m.tk.st.st;    // st as signed int32 -> unsigned
        resultptr[3] = (m.tk.deallocate ? 1 : 0);           // deallocate
        // tile starts at resultptr[4], but TOKEN doesn't use tile data
        
        PMU_PRINTF("C: TOKEN packed - [0-3] = 0x%08x 0x%08x 0x%08x 0x%08x\n", 
               resultptr[0], resultptr[1], resultptr[2], resultptr[3]);
        break;
        
    case MSG_DATA:
        PMU_PRINTF("C: DATA case - PMU(%d,%d) st=%d, tile[0:3]=%08x %08x %08x %08x\n", 
           x, y, m.data.st.st,
           ((uint32_t*)&m.data.t)[0], ((uint32_t*)&m.data.t)[1],
           ((uint32_t*)&m.data.t)[2], ((uint32_t*)&m.data.t)[3]);
        
        resultptr[0] = 0;                                    // tag = C_DATA
        resultptr[1] = 0;                                    // id = 0 for data
        resultptr[2] = (unsigned int)(int32_t)m.data.st.st;  // st as signed int32 -> unsigned
        resultptr[3] = 0;                                    // dealloc=0, pad=0
        
        memcpy(&resultptr[4], &m.data.t, sizeof(Tile));  // sizeof(Tile) should be 32 bytes
        
        PMU_PRINTF("C: DATA packed - [0-3] = 0x%08x 0x%08x 0x%08x 0x%08x\n", 
               resultptr[0], resultptr[1], resultptr[2], resultptr[3]);
        PMU_PRINTF("C: DATA packed - tile[4-7] = 0x%08x 0x%08x 0x%08x 0x%08x\n", 
               resultptr[4], resultptr[5], resultptr[6], resultptr[7]);
        break;
        
    default: // MSG_END
        resultptr[0] = 2;                                    // tag = C_END
        resultptr[1] = 0;                                    // st = 0
        resultptr[2] = 0;                                    // id = 0  
        resultptr[3] = 0;                                    // dealloc=0, pad=0
        break;
    }
}

void c_grid_set_pmu_rank(int y, int x, int rank) {
    PMU_PRINTF("C: Setting [PMU %d, %d] rank to %d\n", x, y, rank);
    PMU_FFLUSH(stdout);
    
    if (!G_singleton) {
        PMU_PRINTF("C: ERROR - G_singleton is NULL in set_pmu_rank!\n");
        PMU_FFLUSH(stdout);
        return;
    }
    
    grid_check_xy(x, y, "c_grid_set_pmu_rank");
    PMU* p = at(x, y);
    if (p) {
        p->rank.st = rank;  // Assuming your PMU struct has a rank field
        PMU_PRINTF("C: Successfully set [PMU %d, %d] rank to %d\n", x, y, rank);
        PMU_FFLUSH(stdout);
    }
}

  // === Pause/Resume BDPI helpers ===
  // On reconfigure: free the one set we're holding (if unused). Local -> free_set; neighbor -> send MSG_DEALLOC.
  static void free_held_unused_set(PMU* p) {
    if (!PMU_GET(p, have_next_free)) return;
    StorageAddr nf = PMU_GET(p, next_free);
    if (nf.set < 0) return;  // off-chip, skip
    if (coords_eq(&nf.coords, &p->coords)) {
      if (!p->mems.set_used[nf.set]) {
        p->space.free_set(p->space.ctx, (uint16_t)nf.set);
        p->mems.set_used[nf.set] = false;
      }
    } else {
      int dir = routing_direction(&p->coords, &nf.coords);
      if (dir != DIR_NONE && p->mems.has_nb[dir] && !fifo_full(&p->ports.out_dealloc[dir])) {
        fifo_enq(&p->ports.out_dealloc[dir], msg_dealloc(p->coords, nf, nf.coords));
      }
    }
    // Direct write: this runs from BDPI reconfiguration, outside the normal
    // tick cycle, so PMU_SET's write-once assertion would fire.
    p->cur.have_next_free = false;
    p->next.have_next_free = false;
    p->set.have_next_free_set = false;
  }

  static inline uint64_t pack_addr64(bool valid, StorageAddr a) {
    uint64_t w = 0;
    if (valid) {
      uint64_t set   = (uint16_t)a.set;
      uint64_t frame = (uint16_t)a.frame;
      uint64_t x16   = (uint16_t)a.coords.x;
      uint64_t y16   = (uint16_t)a.coords.y;
      w = 1ull
        | (set   << 1)
        | (frame << 17)
        | (x16   << 33)
        | (y16   << 49);
    }
    return w;
  }

  static inline StorageAddr unpack_addr64(uint64_t w, bool* out_valid) {
    bool valid = (w & 1ull) != 0;
    if (out_valid) *out_valid = valid;
    StorageAddr a = (StorageAddr){0};
    if (valid) {
      a.set       = (int16_t)((w >> 1)  & 0xFFFF);
      a.frame     = (int16_t)((w >> 17) & 0xFFFF);
      a.coords.x  = (int)((w >> 33) & 0xFFFF);
      a.coords.y  = (int)((w >> 49) & 0xFFFF);
    }
    return a;
  }

  // ActionValue#(Bit#(352)) c_grid_pause_bits (int y, int x)
  // Writes 11x32b words: [0..1]=stored(prev), [2..3]=loaded(next), [4]=token_counter,
  // [5]=store_tok, [6]=flags(store_tok_valid), [7..8]=sb_first, [9]=store_origin packed,
  // [10]=rank (low 8b), input_token_st (next 8b) - for correct load output when chain resumes on different PMU
  void c_grid_pause_bits(unsigned int* resultptr, int y, int x) {
    PMU_PRINTF("C: c_grid_pause_bits called for PMU(%d,%d)\n", x, y);
    grid_check_xy(x, y, "c_grid_pause_bits");
    PMU* p = at(x, y);
    if (!p) {
      PMU_PRINTF("ERROR: c_grid_pause_bits: at(%d,%d) returned NULL\n", x, y);
      for (int i = 0; i < 11; i++) resultptr[i] = 0;
      return;
    }
    
    StorageAddr prev = p->set.prev_set ? p->next.prev : p->cur.prev;
    bool prev_valid = true;

    bool loaded_valid = false;
    StorageAddr next = (StorageAddr){0};
    if (p->cur.self_load_active) {
      loaded_valid = true;
      next = p->cur.next_load_addr.addr;
    } else if (p->cur.loading_for_neighbor) {
      loaded_valid = true;
      next = p->cur.next_load_for_neighbor.addr;
    }

    int n_inflight = p->ports.data_out.n + p->ports.in_mem_read_self.n
                   + p->ports.out_mem_read_self.n;

    if (n_inflight > 0) {
      uint32_t orig_token = p->cur.next_load_addr.orig_token;
      TokID local_tok = global_to_local_tok(orig_token);

      if (local_tok < MAX_ENTRIES && p->mems.first_valid[local_tok]
          && p->mems.first_entry[local_tok].set >= 0) {
        StorageAddr start = p->mems.first_entry[local_tok];
        StorageAddr target = p->cur.next_load_addr.addr;

        StorageAddr chain_buf[MAX_ENTRIES + 1];
        int chain_len = 0;
        StorageAddr pos = start;
        while (chain_len <= MAX_ENTRIES) {
          chain_buf[chain_len++] = pos;
          if (is_chain_tail_at(pos)) break;
          pos = next_in_chain_at(pos);
        }

        int target_idx = chain_len;
        if (p->cur.self_load_active) {
          for (int i = 0; i < chain_len; i++) {
            if (addr_eq(chain_buf[i], target)) {
              target_idx = i;
              break;
            }
          }
        }

        int resume_idx = target_idx - n_inflight;
        if (resume_idx < 0) resume_idx = 0;
        if (resume_idx < chain_len) {
          next = chain_buf[resume_idx];
          loaded_valid = true;
          PMU_PRINTF("C: c_grid_pause_bits: rewound load by %d in-flight tiles "
                     "(target_idx=%d resume_idx=%d chain_len=%d)\n",
                     n_inflight, target_idx, resume_idx, chain_len);
        }
      }
    }

    uint64_t s = pack_addr64(prev_valid, prev);
    uint64_t l = pack_addr64(loaded_valid, next);

    resultptr[0] = (unsigned int)(s & 0xFFFFFFFFu);
    resultptr[1] = (unsigned int)((s >> 32) & 0xFFFFFFFFu);
    resultptr[2] = (unsigned int)(l & 0xFFFFFFFFu);
    resultptr[3] = (unsigned int)((l >> 32) & 0xFFFFFFFFu);
    resultptr[4] = PMU_GET(p, token_counter);

    resultptr[5] = (unsigned int)p->store_tok;
    resultptr[6] = (unsigned int)(p->store_tok_valid ? 1 : 0);
    uint64_t sb = pack_addr64(p->sb_first.set != -2, p->sb_first);
    resultptr[7] = (unsigned int)(sb & 0xFFFFFFFFu);
    resultptr[8] = (unsigned int)((sb >> 32) & 0xFFFFFFFFu);
    resultptr[9] = (unsigned int)((p->store_origin.x & 0xFFFF) | ((p->store_origin.y & 0xFFFF) << 16));
    /* Pack rank (low 8b) and input_token_st (next 8b) for load tail computation on resume */
    int8_t load_token_st = (loaded_valid ? (int8_t)PMU_GET(p, input_token_st).st : 0);
    resultptr[10] = (unsigned int)((p->rank.st & 0xFF) | ((load_token_st & 0xFF) << 8));

    PMU_PRINTF("C: c_grid_pause_bits: prev=(%d,%d) s=%d f=%d, tc=%u, store_tok=%u valid=%d, origin=(%d,%d) rank=%d load_token_st=%d n_inflight=%d\n",
               prev.coords.x, prev.coords.y, prev.set, prev.frame, resultptr[4],
               p->store_tok, p->store_tok_valid, p->store_origin.x, p->store_origin.y, (int)p->rank.st, load_token_st,
               n_inflight);

    p->cur.self_load_active = false;
    p->cur.data_req_in_flight = false;
    p->mp.taken = true;

    if (p->cur.loading_for_neighbor) {
      p->paused_discard_neighbor = true;
      /* Don't zero nb_load_buf - we discard in place until has_next=false or buffer full */
    } else {
      memset(&p->nb_load_buf, 0, sizeof(p->nb_load_buf));
    }

    p->n_saved_tokens = 0;
    {
      Message m;
      if (fifo_peek(&p->ports.token_in, &m) && m.tag == MSG_TOKEN) {
        p->saved_tokens[p->n_saved_tokens++] = m;
        PMU_PRINTF("C: c_grid_pause_bits: saved token from token_in (global=%d)\n", m.tk.id);
      }
      if (fifo_peek(&p->ports.token_out, &m) && m.tag == MSG_TOKEN) {
        p->saved_tokens[p->n_saved_tokens++] = m;
        PMU_PRINTF("C: c_grid_pause_bits: saved token from token_out (global=%d)\n", m.tk.id);
      }
    }

    fifo_init(&p->ports.data_out);
    fifo_init(&p->ports.token_out);
    fifo_init(&p->ports.in_mem_read_self);
    fifo_init(&p->ports.out_mem_read_self);
    fifo_init(&p->ports.token_in);
  }

  // Action c_grid_resume_bits (int y, int x, ...)
  // BSV passes Bit#(64) as TWO 32-bit arguments (LSW first)
  void c_grid_resume_bits(int y, int x,
      unsigned int stored_lo, unsigned int stored_hi,
      unsigned int loaded_lo, unsigned int loaded_hi,
      unsigned int token_counter_in,
      unsigned int store_tok_in, unsigned int store_tok_valid_in,
      unsigned int sb_first_lo, unsigned int sb_first_hi,
      unsigned int store_origin_packed,
      unsigned int rank_in) {
    PMU_PRINTF("C: c_grid_resume_bits called for PMU(%d,%d)\n", x, y);
    
    grid_check_xy(x, y, "c_grid_resume_bits");
    PMU* p = at(x, y);
    if (!p) {
      PMU_PRINTF("ERROR: c_grid_resume_bits: at(%d,%d) returned NULL\n", x, y);
      return;
    }
    free_held_unused_set(p);

    /* Clear queues so the resuming PMU doesn't process the previous
       occupant's pending reserve/dealloc tokens.  Token IDs in the queues
       stay allocated in p->tc (leaked), preserving their first_entry. */
    tokres_init(&p->reserve_q);
    tokd_init(&p->dealloc_q);

    fifo_init(&p->ports.data_out);
    fifo_init(&p->ports.token_out);
    fifo_init(&p->ports.in_mem_read_self);
    fifo_init(&p->ports.out_mem_read_self);

    uint64_t s = ((uint64_t)stored_lo) | (((uint64_t)stored_hi) << 32);
    uint64_t l = ((uint64_t)loaded_lo) | (((uint64_t)loaded_hi) << 32);

    bool s_valid = false, l_valid = false;
    StorageAddr saddr = unpack_addr64(s, &s_valid);
    StorageAddr laddr = unpack_addr64(l, &l_valid);

    /* Clear have_next_free by default; only set when continuing a known chain. */
    p->cur.have_next_free = false;

    if (s_valid) {
      p->cur.prev = saddr;
      if (!coords_eq(&saddr.coords, &p->coords) && saddr.set != -2 && saddr.frame < FRPS - 1) {
        StorageAddr cont = { .set = saddr.set, .frame = (int16_t)(saddr.frame + 1), .coords = saddr.coords };
        p->cur.next_free = cont;
        p->cur.have_next_free = true;
        PMU_PRINTF("C: c_grid_resume_bits: continuing origin set: next_free=(%d,%d) set=%d frame=%d\n",
                   cont.coords.x, cont.coords.y, cont.set, cont.frame);
      }
    }

    if (l_valid) {
      p->cur.self_load_active = true;
      p->cur.loading_for_neighbor = false;
      p->cur.data_req_in_flight = false;
      p->cur.next_load_addr.addr = laddr;
      p->cur.next_load_addr.deallocate = false;
      /* Restore token_st from pause so neighbor-drain tail computes correct out_st */
      int8_t load_token_st = (int8_t)((rank_in >> 8) & 0xFF);
      p->cur.next_load_addr.st = (StopToken){ .st = load_token_st };
      p->cur.next_load_addr.orig_token = 0;
      p->cur.next_load_addr.requestor = p->coords;
      // Direct writes: this runs from BDPI reconfiguration, outside the normal
      // tick cycle, so PMU_SET's write-once assertion would fire.
      p->cur.input_token_st = (StopToken){ .st = load_token_st };
    } else {
      p->cur.self_load_active = false;
      p->cur.loading_for_neighbor = false;
    }
    
    p->cur.token_counter = token_counter_in;

    // Restore store stream builder state
    p->store_tok = (TokID)store_tok_in;
    p->store_tok_valid = (store_tok_valid_in != 0);

    uint64_t sb = ((uint64_t)sb_first_lo) | (((uint64_t)sb_first_hi) << 32);
    bool sb_valid = false;
    StorageAddr sb_addr = unpack_addr64(sb, &sb_valid);
    p->sb_first = sb_valid ? sb_addr : pmu_bogus_prev();

    int origin_x = (int)(store_origin_packed & 0xFFFF);
    int origin_y = (int)((store_origin_packed >> 16) & 0xFFFF);
    p->store_origin = (Coords){ .x = origin_x, .y = origin_y };
    p->store_origin_offset = (uint32_t)(origin_y * NUM_PMUS + origin_x) * MAX_ENTRIES;

    /* NOTE: Do NOT restore rank here. c_grid_set_pmu_rank is called in set_new_config
       BEFORE c_grid_pause, so the saved rank is the NEW stream's rank, not the old one's.
       The correct rank is already set by c_grid_set_pmu_rank before c_grid_resume is called. */

    PMU_PRINTF("C: c_grid_resume_bits: tc=%u store_tok=%u valid=%d origin=(%d,%d) rank=%d\n",
               token_counter_in, store_tok_in, store_tok_valid_in, origin_x, origin_y, (int)(rank_in & 0xFF));

    /* Re-inject tokens that were saved from token_in / token_out during the
       pause at the origin location.  These represent stored-but-not-yet-loaded
       data that would otherwise be lost across the migration. */
    PMU* origin = at(origin_x, origin_y);
    if (origin && origin->n_saved_tokens > 0) {
      for (int i = 0; i < origin->n_saved_tokens; i++) {
        if (!fifo_full(&p->ports.token_in)) {
          fifo_enq_impl(&p->ports.token_in, origin->saved_tokens[i]);
          PMU_PRINTF("C: c_grid_resume_bits: re-injected saved token (global=%d) into token_in\n",
                     origin->saved_tokens[i].tk.id);
        }
      }
      origin->n_saved_tokens = 0;
    }
  }


void c_grid_reset_store_state(int y, int x) {
    PMU_PRINTF("C: c_grid_reset_store_state called for PMU(%d,%d)\n", x, y);
    grid_check_xy(x, y, "c_grid_reset_store_state");
    PMU* p = at(x, y);
    free_held_unused_set(p);

    /* Do NOT call token_counter_init here.  Old occupant's allocated tokens
       must stay marked "in use" so the new occupant gets different local IDs.
       Otherwise first_entry[tok] is overwritten and foreign-token loads from
       the migrated PMU read the wrong data (ghost tiles).
       Tokens sitting in the queues are leaked in tc but harmless. */
    tokres_init(&p->reserve_q);
    tokd_init(&p->dealloc_q);

    fifo_init(&p->ports.data_out);
    fifo_init(&p->ports.token_out);
    fifo_init(&p->ports.in_mem_read_self);
    fifo_init(&p->ports.out_mem_read_self);

    p->cur.prev = pmu_bogus_prev();
    p->sb_first = pmu_bogus_prev();
    p->store_tok_valid = false;
    p->store_tok = (TokID)MAX_ENTRIES;
    p->store_origin = p->coords;
    p->store_origin_offset = p->token_offset;
    p->cur.self_load_active = false;
    p->cur.loading_for_neighbor = false;
    p->cur.data_req_in_flight = false;
    p->cur.have_next_free = false;
    p->paused_discard_neighbor = false;
    memset(&p->nb_load_buf, 0, sizeof(p->nb_load_buf));
}

// ===================== NoC BDPI for ChannelMessage =====================
#define NOC_CH_TILE_WORDS    (sizeof(Tile) / 4)
#define NOC_CH_WORDS         (NOC_CH_HEADER_WORDS + NOC_CH_TILE_WORDS)
#define NOC_CH_BYTES         (NOC_CH_WORDS * 4)

// Can PMU[x,y] accept another NoC message on noc_data_in?
int c_grid_noc_can_put_ch(int x, int y) {
    // PMU_PRINTF("C: c_grid_noc_can_put_ch called for PMU(%d,%d)\n", x, y);
    PMU_FFLUSH(stdout);
    PMU* p = at(x, y);
    int r = !fifo_full(&p->ports.noc_data_in);
    // PMU_PRINTF("C: c_grid_noc_can_put_ch returned %d\n", r);
    PMU_FFLUSH(stdout);
    return r;
}

// Enqueue a "ChannelMessage" (as bits) into PMU[x,y]'s noc_data_in.
// bits is treated exactly like CMsgBits: [tag,id,st,dealloc,tile...]
void c_grid_noc_put_ch(int x, int y, const unsigned int* bits) {
    PMU_PRINTF("C: c_grid_noc_put_ch called for PMU(%d,%d)\n", x, y);
    PMU* p = at(x, y);
    if (fifo_full(&p->ports.noc_data_in)) {
        PMU_PRINTF("C: c_grid_noc_put_ch: FIFO full, cannot enqueue message to PMU(%d,%d)\n", x, y);
        PMU_PRINTF("C: THIS SHOULDNT HAPPEN IF CAN_PUT CHECKED BEFORE\n");
        PMU_FFLUSH(stdout);
        return;
    }

    Message m;
    memset(&m, 0, sizeof(m));

    // Tag
    m.tag = (int)bits[0];

    // origin
    m.origin.x = (int)bits[1];
    m.origin.y = (int)bits[2];

    // target
    m.target.x = (int)bits[3];
    m.target.y = (int)bits[4];

    // dw.data.st
    m.dw.data.st.st = (int)bits[5];

    // dw.loc
    m.dw.loc.set        = (int)bits[6];
    m.dw.loc.frame      = (int)bits[7];
    m.dw.loc.coords.x   = (int)bits[8];
    m.dw.loc.coords.y   = (int)bits[9];

    // dw.has_next
    m.dw.has_next = (bits[10] != 0);

    // dw.next
    m.dw.next.set        = (int)bits[11];
    m.dw.next.frame      = (int)bits[12];
    m.dw.next.coords.x   = (int)bits[13];
    m.dw.next.coords.y   = (int)bits[14];

    // dw.data.t (Tile), starting at word 15
    memcpy(&m.dw.data.t, &bits[NOC_CH_HEADER_WORDS], sizeof(Tile));

    // Only store/load are expected on NoC
    if (m.tag != MSG_STORE && m.tag != MSG_LOAD) {
        PMU_PRINTF("C: c_grid_noc_put_ch: Unexpected tag %d on NoC for PMU(%d,%d)\n", m.tag, x, y);
        // You can assert here if you want
        // fPMU_PRINTF(stderr, "Unexpected tag %d on NoC\n", m.tag);
        return;
    }

    fifo_enq(&p->ports.noc_data_in, m);
    PMU_PRINTF("C: c_grid_noc_put_ch: Enqueued message to PMU(%d,%d) noc_data_in\n", x, y);
}

// Does PMU[x,y] have a NoC message ready on noc_data_out?
int c_grid_noc_can_get_ch(int x, int y) {
    PMU* p = at(x, y);
    return !fifo_empty(&p->ports.noc_data_out);
}

// Dequeue from noc_data_out and pack as ChannelMessage bits (CMsgBits-style)
// for BSV. Only MSG_STORE and MSG_LOAD are produced here.
void c_grid_noc_get_ch(unsigned int* result, int x, int y) {
    PMU* p = at(x, y);

    // Clear buffer to known size
    memset(result, 0, NOC_CH_BYTES);

    if (fifo_empty(&p->ports.noc_data_out)) {
        return;
    }

    Message m;
    fifo_deq(&p->ports.noc_data_out, &m);

    if (m.tag != MSG_STORE && m.tag != MSG_LOAD) {
        // NoC should only see STORE/LOAD
        return;
    }

    // Tag
    result[0] = (uint32_t)m.tag;

    // origin
    result[1] = (uint32_t)m.origin.x;
    result[2] = (uint32_t)m.origin.y;

    // target
    result[3] = (uint32_t)m.target.x;
    result[4] = (uint32_t)m.target.y;

    // dw.data.st.st
    result[5] = (uint32_t)(int32_t)m.dw.data.st.st;

    // dw.loc
    result[6]  = (uint32_t)(int32_t)m.dw.loc.set;
    result[7]  = (uint32_t)(int32_t)m.dw.loc.frame;
    result[8]  = (uint32_t)m.dw.loc.coords.x;
    result[9]  = (uint32_t)m.dw.loc.coords.y;

    // dw.has_next
    result[10] = m.dw.has_next ? 1u : 0u;

    // dw.next
    result[11] = (uint32_t)(int32_t)m.dw.next.set;
    result[12] = (uint32_t)(int32_t)m.dw.next.frame;
    result[13] = (uint32_t)m.dw.next.coords.x;
    result[14] = (uint32_t)m.dw.next.coords.y;

    // Tile at the end
    memcpy(&result[NOC_CH_HEADER_WORDS], &m.dw.data.t, sizeof(Tile));
}

static void grid_display_stats(void) {
    if (!G_singleton) return;

    printf("\n");
    for (int x = 0; x < NUM_PMUS; ++x)
        for (int y = 0; y < NUM_PMUS; ++y)
            pmu_display_stats(&G_singleton->g[x][y]);

    PMUStats agg = {0};
    for (int x = 0; x < NUM_PMUS; ++x) {
        for (int y = 0; y < NUM_PMUS; ++y) {
            PMUStats* s = &G_singleton->g[x][y].stats;
            agg.ctr_stores_onchip       += s->ctr_stores_onchip;
            agg.ctr_stores_offchip      += s->ctr_stores_offchip;
            agg.ctr_stores_neighbor     += s->ctr_stores_neighbor;
            agg.ctr_stores_for_neighbor += s->ctr_stores_for_neighbor;
            agg.ctr_loads_onchip        += s->ctr_loads_onchip;
            agg.ctr_loads_offchip       += s->ctr_loads_offchip;
            agg.ctr_loads_neighbor      += s->ctr_loads_neighbor;
            agg.ctr_loads_served_neighbor += s->ctr_loads_served_neighbor;
            agg.ctr_tokens_emitted      += s->ctr_tokens_emitted;
            agg.ctr_sets_freed          += s->ctr_sets_freed;
            agg.ctr_total_cycles        += s->ctr_total_cycles;
            agg.ctr_busy_cycles         += s->ctr_busy_cycles;
            agg.ctr_offchip_reads       += s->ctr_offchip_reads;
            agg.ctr_offchip_tiles_read  += s->ctr_offchip_tiles_read;
            agg.ctr_offchip_tiles_written += s->ctr_offchip_tiles_written;
        }
    }

    uint32_t total_stores = agg.ctr_stores_onchip + agg.ctr_stores_offchip + agg.ctr_stores_neighbor;
    uint32_t total_loads  = agg.ctr_loads_onchip  + agg.ctr_loads_offchip  + agg.ctr_loads_neighbor;
    uint32_t total_accesses = total_stores + total_loads;
    uint32_t total_capacity = NUM_PMUS * NUM_PMUS * SETS * FRPS;
    uint32_t max_cycles = 0;
    for (int x = 0; x < NUM_PMUS; ++x)
        for (int y = 0; y < NUM_PMUS; ++y)
            if (G_singleton->g[x][y].stats.ctr_total_cycles > max_cycles)
                max_cycles = G_singleton->g[x][y].stats.ctr_total_cycles;

    printf("+----------------------------------------------------------\n");
    printf("| PMU Grid (%dx%d, %u total on-chip tiles)\n", NUM_PMUS, NUM_PMUS, total_capacity);
    printf("+----------------------------------------------------------\n");
    printf("| Total writes:  %6u  (on-chip: %u, off-chip: %u, neighbor: %u)\n",
           total_stores, agg.ctr_stores_onchip, agg.ctr_stores_offchip, agg.ctr_stores_neighbor);
    printf("| Total reads:   %6u  (on-chip: %u, off-chip: %u, neighbor: %u)\n",
           total_loads, agg.ctr_loads_onchip, agg.ctr_loads_offchip, agg.ctr_loads_neighbor);
    if (total_accesses > 0)
        printf("| Overall on-chip rate: %u%%\n",
               (agg.ctr_stores_onchip + agg.ctr_loads_onchip) * 100 / total_accesses);
    printf("| Cross-PMU stores: %4u  (stored for neighbor)\n", agg.ctr_stores_for_neighbor);
    printf("| Cross-PMU loads:  %4u  (served for neighbor)\n", agg.ctr_loads_served_neighbor);
    printf("| Tokens emitted: %6u\n", agg.ctr_tokens_emitted);
    printf("| Sets freed:     %6u\n", agg.ctr_sets_freed);
    printf("| Off-chip: %u reads (%u tiles read), %u tiles written\n",
           agg.ctr_offchip_reads, agg.ctr_offchip_tiles_read, agg.ctr_offchip_tiles_written);
    printf("| Max cycles (any PMU): %u\n", max_cycles);
    printf("+----------------------------------------------------------\n");
    fflush(stdout);
}