// grid.c
#include <stdlib.h>
#include "pmu.h"   // must define NUM_PMUS, PMU, pmu_init/pmu_tick_*
#include "types.h" // must define Coords, DIRS
#include "policy_rr_firstfree.h" // must define make_rr_policy, make_space_first_free
#include <stdint.h>

#pragma pack(push,1)
typedef struct {
  uint32_t tag;          // 0=C_DATA, 1=C_TOKEN, 2=C_END
  int32_t  st;           // StopToken
  uint32_t id;           // when TOKEN
  uint8_t  dealloc;      // when TOKEN (0/1)
  uint8_t  pad[3];      // padding to align to 8 bytes
  Tile     tile;         // when DATA
} CPortMsg;
#pragma pack(pop)

typedef uint8_t CMsgBits[80];

// Opaque API (use these from the test)
Grid* grid_create(void) {
  Grid* grid = (Grid*)malloc(sizeof(Grid));
  if (!grid) return NULL;
  for (int x = 0; x < NUM_PMUS; ++x) {
    for (int y = 0; y < NUM_PMUS; ++y) {
        PMU *p = &grid->g[x][y];
        pmu_init(p, (Coords){.x = x, .y = y}, (StopToken){1}, make_rr_policy(), make_space_first_free(p->mems.set_free, SETS));
        p->mems.has_nb[N] = (y > 0);
        p->mems.has_nb[S] = (y + 1 < NUM_PMUS);
        p->mems.has_nb[W] = (x > 0);
        p->mems.has_nb[E] = (x + 1 < NUM_PMUS);
    }
  }
  return grid;
}

void grid_destroy(Grid* grid) { free(grid); }

PMU* grid_get(Grid* grid, int x, int y) { return &grid->g[x][y]; }

void grid_tick_compute(Grid* grid) {
  for (int x = 0; x < NUM_PMUS; ++x)
    for (int y = 0; y < NUM_PMUS; ++y)
      pmu_tick_compute(&grid->g[x][y]);
}

void grid_tick_commit(Grid* grid) {
  for (int x = 0; x < NUM_PMUS; ++x) {
    for (int y = 0; y < NUM_PMUS; ++y) {
      PMU* north = (y > 0)              ? &grid->g[x][y-1] : NULL;
      PMU* south = (y < NUM_PMUS - 1)   ? &grid->g[x][y+1] : NULL;
      PMU* west  = (x > 0)              ? &grid->g[x-1][y] : NULL;
      PMU* east  = (x < NUM_PMUS - 1)   ? &grid->g[x+1][y] : NULL;
      PMU* nb[DIRS] = { north, south, west, east }; // {N,S,W,E}
      pmu_tick_commit(&grid->g[x][y], nb);
    }
  }
}

#include <stdint.h>
#include <string.h>

static Grid* G_singleton = NULL;

int c_grid_create(int W, int H) {
    printf("CMsgBits size: %zu bytes\n", sizeof(CMsgBits));
    printf("CPortMsg size: %zu bytes\n", sizeof(CPortMsg));
    printf("Tile size: %zu bytes\n", sizeof(Tile));
    fflush(stdout);
  (void)W; (void)H;                 // NUM_PMUS already fixed in C
  if (!G_singleton) G_singleton = grid_create();
  return 0;
}

static inline PMU* at(int x,int y){ 
    fflush(stdout);
    
    if (!G_singleton) {
        printf("C: FATAL - G_singleton is NULL in at()!\n");
        fflush(stdout);
        G_singleton = grid_create();
        if (!G_singleton) {
            printf("C: FATAL - grid_create() failed in at()!\n");
            fflush(stdout);
            exit(1); // or handle error appropriately
        }
        printf("C: Successfully created G_singleton in at()\n");
        fflush(stdout);
        // return NULL;  // This will cause issues, but at least you'll see the error
    }
    return grid_get(G_singleton, x, y); 
}

int c_grid_can_put(int x,int y,int port) {
  PMU* p = at(x,y);
  return (port==0) ? !fifo_full(&p->ports.data_in)
                   : !fifo_full(&p->ports.token_in);
}

// port: 0=data, 1=token  (matches PMU_IFC)
void c_grid_put(int x,int y,int port, const unsigned int* bits) {
    printf("c_grid_put to (%d,%d) port %d\n", x, y, port); fflush(stdout);
    fflush(stdout);
  Message m; memcpy(&m, bits, sizeof(Message));
  PMU* p = at(x,y);
  if (port==0) fifo_enq(&p->ports.data_in,  m);
  else         fifo_enq(&p->ports.token_in, m);
}

int c_grid_can_get(int x,int y,int port) {
  PMU* p = at(x,y);
  return (port==0) ? !fifo_empty(&p->ports.token_out)
                   : !fifo_empty(&p->ports.data_out);
}

unsigned int* c_grid_get(int x,int y,int port) {
  static Message m;                 // BDPI copies result immediately
  PMU* p = at(x,y);
  if (port==0) fifo_deq(&p->ports.token_out,&m);
  else         fifo_deq(&p->ports.data_out,&m);
  return (unsigned int*)&m;
}

void c_grid_tick_compute(void){ grid_tick_compute(G_singleton); }
void c_grid_tick_commit (void){ grid_tick_commit (G_singleton); }
void c_grid_tick(void) {
    fifo_epoch++; 
}

// PUT: bits -> Message
void c_grid_put_bits(int32_t x, int32_t y, int32_t port, uint32_t tag, int32_t st, uint32_t id, uint8_t dealloc, Tile tile) {
    CPortMsg pm = {
        .tag = tag,
        .st = st,
        .id = id,
        .dealloc = dealloc,
        .pad = {0,0,0},
        .tile = tile
    };
  PMU* p = at(x,y);
  Message m; memset(&m, 0, sizeof(m));
  printf("C: PMU[%d,%d] c_grid_put_bits fields are: tag=%u st=%d id=%u dealloc=%u\n", x, y, pm.tag, pm.st, pm.id, pm.dealloc); fflush(stdout);
  switch (pm.tag) {
    case 0: // C_DATA
        printf("CASE 0: c_grid_put_bits to (%d,%d) port %d\n", x, y, port); fflush(stdout);
      m.tag = 0;
      m.data.t  = pm.tile;
      m.data.st = (StopToken){ .st = pm.st };
      printf("C: c_grid_get_bits got STOP TOKEN %u from PMU(%d,%d) at cycle %d\n", pm.st, x, y, p->cycle); fflush(stdout);
      break;
    case 1: // C_TOKEN
        printf("Case 1: c_grid_put_bits to (%d,%d) port %d\n", x, y, port); fflush(stdout);
      m.tag = 1;
      m.tk.id = pm.id;
      m.tk.deallocate = (pm.dealloc != 0);
      m.tk.st = (StopToken){ .st = pm.st };
      break;
    default: // C_END
        printf("Case 2: C: c_grid_put_bits got END message for port %d PMU(%d,%d) at cycle %d\n", port, x, y, p->cycle);
        fflush(stdout);
        if (fifo_full(port==0 ? &p->ports.data_in : &p->ports.token_in)) {
            printf("C: WARNING - FIFO full when trying to enqueue END message to port %d PMU(%d,%d) at cycle %d\n", port, x, y, p->cycle);
            fflush(stdout);
            return; // or handle as needed
        }
      m.tag = 2;
      break;
  }
  if (port==0) fifo_enq(&p->ports.data_in,  m);
  else         fifo_enq(&p->ports.token_in, m);
}

// GET: Message -> bits
void c_grid_get_bits(unsigned int* resultptr, int x, int y, int port) {
    PMU* p = at(x,y);
    Message m;
    if (port==0) fifo_deq(&p->ports.token_out,&m);
    else         fifo_deq(&p->ports.data_out, &m);

    // Clear the entire 80-byte (640-bit) buffer
    memset(resultptr, 0, 80);

    switch (m.tag) {
    case MSG_TOKEN:
        printf("C: TOKEN case - id=%u, dealloc=%u, st=%d\n", 
               m.tk.id, m.tk.deallocate, m.tk.st.st);
               
        // Pack according to BlueSpec struct layout:
        // Bit#(32) tag, StopToken st, Bit#(32) id, Bit#(8) dealloc, Bit#(24) pad, Tile tile
        resultptr[0] = 1;                                    // tag = C_TOKEN
        resultptr[1] = (unsigned int)(int32_t)m.tk.st.st;    // st as signed int32 -> unsigned
        resultptr[2] = m.tk.id;                              // id
        resultptr[3] = (m.tk.deallocate ? 1 : 0);           // dealloc + pad=0
        // tile starts at resultptr[4], but TOKEN doesn't use tile data
        
        printf("C: TOKEN packed - [0-3] = 0x%08x 0x%08x 0x%08x 0x%08x\n", 
               resultptr[0], resultptr[1], resultptr[2], resultptr[3]);
        break;
        
    case MSG_DATA:
        printf("C: DATA case - st=%d, tile[0:3]=%08x %08x %08x %08x\n", 
           m.data.st.st,
           ((uint32_t*)&m.data.t)[0], ((uint32_t*)&m.data.t)[1],
           ((uint32_t*)&m.data.t)[2], ((uint32_t*)&m.data.t)[3]);
        
        resultptr[0] = 0;                                    // tag = C_DATA
        resultptr[1] = (unsigned int)(int32_t)m.data.st.st;  // st as signed int32 -> unsigned
        resultptr[2] = 0;                                    // id = 0 for data
        resultptr[3] = 0;                                    // dealloc=0, pad=0
        
        // Copy tile data: 512 bits = 64 bytes starting at word 4
        memcpy(&resultptr[4], &m.data.t, 64);  // sizeof(Tile) should be 64 bytes
        
        printf("C: DATA packed - [0-3] = 0x%08x 0x%08x 0x%08x 0x%08x\n", 
               resultptr[0], resultptr[1], resultptr[2], resultptr[3]);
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
    printf("C: Setting [PMU %d, %d] rank to %d\n", x, y, rank);
    fflush(stdout);
    
    if (!G_singleton) {
        printf("C: ERROR - G_singleton is NULL in set_pmu_rank!\n");
        fflush(stdout);
        return;
    }
    
    PMU* p = at(x, y);
    if (p) {
        p->rank.st = rank;  // Assuming your PMU struct has a rank field
        printf("C: Successfully set [PMU %d, %d] rank to %d\n", x, y, rank);
        fflush(stdout);
    }
}