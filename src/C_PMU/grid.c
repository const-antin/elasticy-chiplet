// grid.c
#include <stdlib.h>
#include "pmu.h"   // must define NUM_PMUS, PMU, pmu_init/pmu_tick_*
#include "types.h" // must define Coords, DIRS
#include "policy_rr_firstfree.h" // must define make_rr_policy, make_space_first_free
#include <stdint.h>

#pragma pack(push,1)
typedef struct {
  uint32_t tag;          // 0=C_DATA, 1=C_TOKEN, 2=C_END
  Tile     tile;         // when DATA
  int32_t  st;           // StopToken
  uint32_t id;           // when TOKEN
  uint8_t  dealloc;      // when TOKEN (0/1)
  uint8_t  pad[3];      // padding to align to 8 bytes
} __attribute__((packed)) CPortMsg;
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
void c_grid_put_bits(CMsgBits bits, int32_t x, int32_t y, int32_t port) {
  CPortMsg pm; memcpy(&pm, &bits, sizeof(CPortMsg));
  PMU* p = at(x,y);
  Message m; memset(&m, 0, sizeof(m));
  for (int i = 0; i < 80; i++) {
      printf("C: Bits are: %x\n", bits[i]); fflush(stdout);
  }
  switch (pm.tag) {
    case 0: // C_DATA
        printf("CASE 0: c_grid_put_bits to (%d,%d) port %d\n", x, y, port); fflush(stdout);
      m.tag = MSG_DATA;
      m.data.t  = pm.tile;
      m.data.st = (StopToken){ .st = pm.st };
      printf("C: c_grid_get_bits got STOP TOKEN %u from PMU(%d,%d) at cycle %d\n", pm.st, x, y, p->cycle); fflush(stdout);
      break;
    case 1: // C_TOKEN
        printf("Case 1: c_grid_put_bits to (%d,%d) port %d\n", x, y, port); fflush(stdout);
      m.tag = MSG_TOKEN;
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
      m.tag = MSG_END;
      break;
  }
  if (port==0) fifo_enq(&p->ports.data_in,  m);
  else         fifo_enq(&p->ports.token_in, m);
}

// GET: Message -> bits
void c_grid_get_bits(CMsgBits bits, int x,int y,int port){
    static CPortMsg pm; memset(&pm, 0, sizeof(pm));
    PMU* p = at(x,y);
    Message m;
    if (port==0) fifo_deq(&p->ports.token_out,&m);
    else         fifo_deq(&p->ports.data_out, &m);

    switch (m.tag) {
    case MSG_DATA:
        pm.tag = 0;
        pm.tile = m.data.t;
        pm.st   = m.data.st.st;
        break;
    case MSG_TOKEN:
        pm.tag = 1;
        pm.id  = m.tk.id;
        pm.dealloc = m.tk.deallocate ? 1 : 0;
        pm.st  = m.tk.st.st;
        break;
    default: // MSG_END
        pm.tag = 2;
        break;
    }
    memcpy(&bits, &pm, 80 * sizeof(uint8_t));
}

void c_grid_set_pmu_rank(int x, int y, int rank) {
    printf("C: Setting PMU (%d,%d) rank to %d\n", x, y, rank);
    fflush(stdout);
    
    if (!G_singleton) {
        printf("C: ERROR - G_singleton is NULL in set_pmu_rank!\n");
        fflush(stdout);
        return;
    }
    
    PMU* p = at(x, y);
    if (p) {
        p->rank.st = rank;  // Assuming your PMU struct has a rank field
        printf("C: Successfully set PMU (%d,%d) rank to %d\n", x, y, rank);
        fflush(stdout);
    }
}