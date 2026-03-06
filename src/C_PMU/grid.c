// grid.c
#include <stdlib.h>
#include "pmu.h"   // must define NUM_PMUS, PMU, pmu_init/pmu_tick_*
#include "types.h" // must define Coords, DIRS
#include "policy_rr_firstfree.h" // must define make_rr_policy, make_space_first_free
#include "off_chip.h"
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

  // ActionValue#(Bit#(256)) c_grid_pause_bits (int y, int x)
  // Writes 8 x 32b words into resultptr:
  //   [0..1] = stored(prev)          64b
  //   [2..3] = loaded(next)          64b
  //   [4]    = token_counter         32b
  //   [5..6] = sb_first              64b
  //   [7]    = store_tok | flags     32b  (bit 31 = store_tok_valid, bit 30 = current_token_emitted)
  void c_grid_pause_bits(unsigned int* resultptr, int y, int x) {
    PMU_PRINTF("C: c_grid_pause_bits called for PMU(%d,%d)\n", x, y);
    PMU_FFLUSH(stdout);
    grid_check_xy(x, y, "c_grid_pause_bits");
    PMU* p = at(x, y);
    if (!p) {
      PMU_PRINTF("ERROR: c_grid_pause_bits: at(%d,%d) returned NULL\n", x, y);
      PMU_FFLUSH(stdout);
      for (int i = 0; i < 8; i++) resultptr[i] = 0;
      return;
    }

    // Previous stored location: use staged value if available, otherwise use committed value
    StorageAddr prev = p->set.prev_set ? p->next.prev : p->cur.prev;
    bool prev_valid = true;
    PMU_PRINTF("C: c_grid_pause_bits: prev (set=%d, frame=%d, coords=(%d,%d))\n",
           prev.set, prev.frame, prev.coords.x, prev.coords.y);

    // Next to load: prefer self-load context; else neighbor-load; else invalid
    bool loaded_valid = false;
    StorageAddr next = (StorageAddr){0};
    if (p->cur.self_load_active) {
      loaded_valid = true;
      next = p->cur.next_load_addr.addr;
    } else if (p->cur.loading_for_neighbor) {
      loaded_valid = true;
      next = p->cur.next_load_for_neighbor.addr;
    }

    uint64_t s = pack_addr64(prev_valid, prev);
    uint64_t l = pack_addr64(loaded_valid, next);

    resultptr[0] = (unsigned int)(s & 0xFFFFFFFFu);
    resultptr[1] = (unsigned int)((s >> 32) & 0xFFFFFFFFu);
    resultptr[2] = (unsigned int)(l & 0xFFFFFFFFu);
    resultptr[3] = (unsigned int)((l >> 32) & 0xFFFFFFFFu);

    resultptr[4] = PMU_GET(p, token_counter);

    // Capture store-builder state: sb_first, store_tok, store_tok_valid, current_token_emitted
    bool sb_valid = (p->sb_first.set != -2);
    uint64_t sb = pack_addr64(sb_valid, p->sb_first);
    resultptr[5] = (unsigned int)(sb & 0xFFFFFFFFu);
    resultptr[6] = (unsigned int)((sb >> 32) & 0xFFFFFFFFu);

    uint32_t tok_word = (p->store_tok & 0x3FFFFFFFu);
    if (p->store_tok_valid)       tok_word |= (1u << 31);
    if (p->current_token_emitted) tok_word |= (1u << 30);
    resultptr[7] = tok_word;

    PMU_PRINTF("C: c_grid_pause_bits: token_counter=%u sb_first_valid=%d store_tok=%u store_tok_valid=%d current_token_emitted=%d\n",
           resultptr[4], sb_valid, p->store_tok, p->store_tok_valid, p->current_token_emitted);
    PMU_FFLUSH(stdout);

    // Force PMU to pause any ongoing or future loads immediately
    p->cur.self_load_active = false;
    p->cur.loading_for_neighbor = false;
    p->cur.data_req_in_flight = false;
    p->mp.taken = true;
    memset(&p->nb_load_buf, 0, sizeof(p->nb_load_buf));
  }

  // Migrate a partial chain from an old PMU to the local PMU.
  // Copies tiles, builds local chain links, and frees the old sets.
  static void migrate_partial_chain(PMU* p) {
    Coords old_coords = p->sb_first.coords;
    PMU* old = at(old_coords.x, old_coords.y);
    StorageAddr src = p->sb_first;

    StorageAddr new_first = { -2, 0, { 0, 0 } };
    StorageAddr new_prev  = { -2, 0, { 0, 0 } };
    int cur_set = -1;

    PMU_PRINTF("C: migrate_partial_chain: PMU(%d,%d) <- PMU(%d,%d) starting at set=%d fr=%d\n",
           p->coords.x, p->coords.y, old_coords.x, old_coords.y, src.set, src.frame);
    PMU_FFLUSH(stdout);

    int count = 0;
    while (true) {
      int frame;
      if (cur_set < 0 || (new_prev.set >= 0 && new_prev.frame == FRPS - 1)) {
        // Allocate a new local set
        cur_set = -1;
        for (int s = 0; s < SETS; s++) {
          if (p->mems.set_free[s]) { cur_set = s; p->mems.set_free[s] = false; break; }
        }
        if (cur_set < 0) {
          PMU_PRINTF("C: migrate_partial_chain: out of local space after %d tiles\n", count);
          PMU_FFLUSH(stdout);
          break;
        }
        frame = 0;
      } else {
        frame = new_prev.frame + 1;
      }

      // Copy tile from old location
      p->mems.mem[cur_set][frame] = old->mems.mem[src.set][src.frame];

      StorageAddr loc = { (int16_t)cur_set, (int16_t)frame, p->coords };
      if (new_first.set == -2) new_first = loc;

      // Link from previous tile
      if (new_prev.set >= 0) {
        p->mems.next_valid[new_prev.set][new_prev.frame] = true;
        p->mems.next_ptr[new_prev.set][new_prev.frame] = loc;
      }
      new_prev = loc;
      count++;

      // Check if old chain continues
      bool tail = !old->mems.next_valid[src.set][src.frame];

      // Free old set when we leave it (last frame used or chain ends)
      if (tail || src.frame == FRPS - 1) {
        old->mems.set_free[src.set] = true;
        old->mems.next_valid[src.set][src.frame] = false;
      }

      if (tail) break;

      // Advance in old chain
      src = old->mems.next_ptr[src.set][src.frame];
    }

    // The last migrated tile has no successor yet
    p->mems.next_valid[new_prev.set][new_prev.frame] = false;

    p->sb_first  = new_first;
    p->cur.prev  = new_prev;

    PMU_PRINTF("C: migrate_partial_chain: copied %d tiles, new_first=(%d,%d) new_prev=set=%d,fr=%d\n",
           count, new_first.set, new_first.frame, new_prev.set, new_prev.frame);
    PMU_FFLUSH(stdout);
  }

  // Action c_grid_resume_bits (int y, int x, stored, loaded, token_counter, sb_first, tok_flags)
  // BSV passes each Bit#(64) as TWO 32-bit arguments (LSW first)
  void c_grid_resume_bits(int y, int x,
      unsigned int stored_lo, unsigned int stored_hi,
      unsigned int loaded_lo, unsigned int loaded_hi,
      unsigned int token_counter_in,
      unsigned int sb_first_lo, unsigned int sb_first_hi,
      unsigned int tok_flags) {
    PMU_PRINTF("C: c_grid_resume_bits called for PMU(%d,%d)\n", x, y);
    PMU_FFLUSH(stdout);

    grid_check_xy(x, y, "c_grid_resume_bits");
    PMU* p = at(x, y);
    if (!p) {
      PMU_PRINTF("ERROR: c_grid_resume_bits: at(%d,%d) returned NULL\n", x, y);
      PMU_FFLUSH(stdout);
      return;
    }

    // Restore load state
    uint64_t l = ((uint64_t)loaded_lo) | (((uint64_t)loaded_hi) << 32);
    bool l_valid = false;
    StorageAddr laddr = unpack_addr64(l, &l_valid);

    if (l_valid) {
      p->cur.self_load_active = true;
      p->cur.data_req_in_flight = false;
      p->cur.next_load_addr.addr = laddr;
      p->cur.next_load_addr.deallocate = false;
      p->cur.next_load_addr.st = (StopToken){ .st = 0 };
      p->cur.next_load_addr.orig_token = 0;
      p->cur.next_load_addr.requestor = p->coords;
    } else {
      p->cur.self_load_active = false;
    }

    PMU_SET(p, token_counter, token_counter_in);

    // Restore store-builder state
    uint64_t sb = ((uint64_t)sb_first_lo) | (((uint64_t)sb_first_hi) << 32);
    bool sb_valid = false;
    StorageAddr sb_addr = unpack_addr64(sb, &sb_valid);
    if (sb_valid) {
      p->sb_first = sb_addr;
    } else {
      p->sb_first = (StorageAddr){ -2, 0, { 0, 0 } };
    }

    p->store_tok_valid       = (tok_flags & (1u << 31)) != 0;
    p->current_token_emitted = (tok_flags & (1u << 30)) != 0;
    p->store_tok             = (TokID)(tok_flags & 0x3FFFFFFFu);

    if (p->store_tok_valid && p->store_tok < MAX_ENTRIES) {
      p->tc.free_list[p->store_tok] = 0;
    }

    // Restore prev (stored location)
    uint64_t s = ((uint64_t)stored_lo) | (((uint64_t)stored_hi) << 32);
    bool s_valid = false;
    StorageAddr saddr = unpack_addr64(s, &s_valid);
    if (s_valid) {
      p->cur.prev = saddr;
    }

    // If a partial store chain exists at a different PMU, migrate it locally
    // so the chain is entirely on this PMU (avoids mid-set cross-PMU linking).
    if (p->store_tok_valid && sb_valid &&
        (p->sb_first.coords.x != p->coords.x || p->sb_first.coords.y != p->coords.y)) {
      migrate_partial_chain(p);
    }

    PMU_PRINTF("C: c_grid_resume_bits: load_valid=%d tc=%u sb_first=(%d,%d) store_tok=%u stv=%d cte=%d prev=(%d,%d,%d,%d)\n",
           l_valid, token_counter_in,
           p->sb_first.set, p->sb_first.frame,
           p->store_tok, p->store_tok_valid, p->current_token_emitted,
           p->cur.prev.set, p->cur.prev.frame, p->cur.prev.coords.x, p->cur.prev.coords.y);
    PMU_FFLUSH(stdout);
  }


void c_grid_reset_store_state(int y, int x) {
    grid_check_xy(x, y, "c_grid_reset_store_state");
    PMU* p = at(x, y);
    PMU_PRINTF("C: c_grid_reset_store_state called for PMU(%d,%d) noc_data_in.n=%d\n", x, y, p->ports.noc_data_in.n);

    memset(&p->cur, 0, sizeof(p->cur));
    memset(&p->next, 0, sizeof(p->next));
    memset(&p->set, 0, sizeof(p->set));
    memset(&p->wires, 0, sizeof(p->wires));
    memset(&p->wires_valid, 0, sizeof(p->wires_valid));

    p->cur.prev = (StorageAddr){ -2, 0, { 0, 0 } };
    p->cur.self_load_token = (TokID)MAX_ENTRIES;

    p->sb_first = (StorageAddr){ -2, 0, { 0, 0 } };
    p->store_tok_valid = false;
    p->store_tok = (TokID)MAX_ENTRIES;
    p->current_token_emitted = false;

    for (int d = 0; d < DIRS; ++d) {
        fifo_init(&p->ports.in_req_space[d]);
        fifo_init(&p->ports.out_req_space[d]);
        fifo_init(&p->ports.in_rsp_space[d]);
        fifo_init(&p->ports.out_rsp_space[d]);
        fifo_init(&p->ports.in_req_data[d]);
        fifo_init(&p->ports.out_req_data[d]);
        fifo_init(&p->ports.in_dealloc[d]);
        fifo_init(&p->ports.out_dealloc[d]);
        fifo_init(&p->ports.in_upd[d]);
        fifo_init(&p->ports.out_upd[d]);
    }
    // NOTE: Do NOT clear noc_data_in here. During reconfiguration the BSV
    // handle_neighbor rule may have already enqueued an in-flight neighbor
    // store message; clearing the FIFO would silently drop it, breaking
    // cross-PMU memory chains.
    // fifo_init(&p->ports.noc_data_in);
    fifo_init(&p->ports.noc_data_out);
    fifo_init(&p->ports.in_mem_read_self);
    fifo_init(&p->ports.out_mem_read_self);
    fifo_init(&p->ports.in_mem_read_nb);
    fifo_init(&p->ports.out_mem_read_nb);
    fifo_init(&p->ports.data_in);
    fifo_init(&p->ports.data_out);
    fifo_init(&p->ports.token_in);
    fifo_init(&p->ports.token_out);

    token_counter_init(&p->tc);
    tokres_init(&p->reserve_q);
    tokd_init(&p->dealloc_q);

    memset(&p->sload, 0, sizeof(p->sload));
    memset(&p->nb_load_buf, 0, sizeof(p->nb_load_buf));
    p->pending_dealloc_count = 0;
    p->pending_dealloc_head = 0;
    p->pending_dealloc_tail = 0;
    p->mp = (MemReadPort){0};
    p->upd.n = 0;

    offchip_buffer_init(p);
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

    int pre_n = p->ports.noc_data_in.n;
    fifo_enq(&p->ports.noc_data_in, m);
    PMU_PRINTF("C: c_grid_noc_put_ch: Enqueued message to PMU(%d,%d) noc_data_in (n: %d->%d, tag=%d, set=%d, frame=%d)\n",
               x, y, pre_n, p->ports.noc_data_in.n, m.tag, m.dw.loc.set, m.dw.loc.frame);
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