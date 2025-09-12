// grid.c
#include <stdlib.h>
#include "pmu.h"   // must define NUM_PMUS, PMU, pmu_init/pmu_tick_*
#include "types.h" // must define Coords, DIRS
#include "policy_rr_firstfree.h" // must define make_rr_policy, make_space_first_free

typedef struct Grid {
  PMU g[NUM_PMUS][NUM_PMUS];  // index as g[x][y] to match pmus[x][y]
} Grid;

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
