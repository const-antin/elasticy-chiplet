// test_pmu_grid2.c
#include <stdio.h>
#include <string.h>
#include "../pmu.h"     // PMU, Message, enums
// Opaque grid API
typedef struct Grid Grid;
Grid* grid_create(void);
void  grid_destroy(Grid*);
PMU*  grid_get(Grid*, int x, int y);
void  grid_tick_compute(Grid*);
void  grid_tick_commit(Grid*);

// ----- Test config (matches BSV bench) -----
#define NUM_TEST_VALUES1 28
#define NUM_TEST_VALUES2 17
#define TILE_WORDS 8

static TaggedTile testValues(unsigned i, int num_values) {
  TaggedTile out; memset(&out, 0, sizeof(out));

  // StopToken: i==3 -> 1, last -> 2, else 0
  StopToken token = (StopToken){0};
  if (i == 3) token = (StopToken){1};
  if ((int)i == num_values - 1) token = (StopToken){2};
  out.st = token;

  // Payload: mat[k][l] = (TILE_SIZE^2)*i + TILE_SIZE*k + l (row-major)
  const unsigned tile_size  = TILE_SIZE;
  const unsigned tile_words = tile_size * tile_size;
  const unsigned base       = tile_words * i;

  for (unsigned k = 0; k < tile_size; ++k)
    for (unsigned l = 0; l < tile_size; ++l) {
      unsigned idx = k * tile_size + l;
      out.t.word[idx] = base + idx;
    }

  return out;
}

static void handle_token(PMU* p) {
  Message m;
  if (!fifo_peek(&p->ports.token_out, &m)) return;
  if (m.tag == MSG_TOKEN) {
    fifo_deq(&p->ports.token_out, &m);
    printf("[TESTBENCH] Got token %u %d %u\n", m.tk.id, (int)m.tk.deallocate, ST_VAL(m.tk.st));
    // loop back with deallocate=false
    fifo_enq(&p->ports.token_in, msg_token(p->coords, m.tk.id, false, m.tk.st));
  } else if (m.tag == MSG_END) {
    fifo_deq(&p->ports.token_out, &m);
    printf("[TESTBENCH] End token received in token out\n");
    fifo_enq(&p->ports.token_in, msg_end());
  }
}

static int handle_data_and_check(PMU* p, unsigned* valIdx, int total, const char* label) {
  Message v;
  if (!fifo_peek(&p->ports.data_out, &v)) return 0;
  if (v.tag == MSG_DATA) {
    fifo_deq(&p->ports.data_out, &v);
    TaggedTile exp = testValues(*valIdx, total);
    (*valIdx)++;
    if (tile_eq(&v.data.t, &exp.t) && stoptoken_eq(&v.data.st, &exp.st))
      printf("[TESTBENCH] PASSED (%s): Expected st=%u, Got st=%u\n", label, ST_VAL(exp.st), ST_VAL(v.data.st));
    else
      printf("[TESTBENCH] FAILED (%s): Expected st=%u, Got st=%u\n", label, ST_VAL(exp.st), ST_VAL(v.data.st));
    return 0;
  } else if (v.tag == MSG_END) {
    fifo_deq(&p->ports.data_out, &v);
    printf("[TESTBENCH] End token received\n");
    printf("All tests completed at cycle %u\n", p->cycle);
    return 2;
  }
  return 0;
}

int main(void) {
  Grid* grid = grid_create();
  if (!grid) { fprintf(stderr, "alloc failed\n"); return 1; }
  printf("[GRID] Created %dx%d PMU grid\n", NUM_PMUS, NUM_PMUS);

  PMU* p11 = grid_get(grid, 1, 1);
  PMU* p21 = grid_get(grid, 2, 1);

  unsigned put0=0, put1=0; int sent_end0=0, sent_end1=0;
  unsigned val0=0, val1=0; int done0=0, done1=0;

  printf("[TESTBENCH] Starting test, sending %d values and %d values\n", NUM_TEST_VALUES1, NUM_TEST_VALUES2);
  int num_cycles = 50000;
  for (int cyc = 0; cyc < num_cycles; ++cyc) {
    fifo_epoch = (uint32_t)cyc;
    // Drive inputs (one per cycle per stream if space)
    if (put0 < NUM_TEST_VALUES1 && !fifo_full(&p11->ports.data_in)) {
      TaggedTile tv = testValues(put0, NUM_TEST_VALUES1);
      fifo_enq(&p11->ports.data_in, msg_data(p11->coords, tv.t, tv.st));
      put0++;
    } else if (put0 == NUM_TEST_VALUES1 && !sent_end0 && !fifo_full(&p11->ports.data_in)) {
      fifo_enq(&p11->ports.data_in, msg_end());
      sent_end0 = 1;
      printf("[TESTBENCH] Cycle %d: Sent %d values\n", cyc, put0);
    }
    if (put1 < NUM_TEST_VALUES2 && !fifo_full(&p21->ports.data_in)) {
      TaggedTile tv = testValues(put1, NUM_TEST_VALUES2);
      fifo_enq(&p21->ports.data_in, msg_data(p21->coords, tv.t, tv.st));
      put1++;
    } else if (put1 == NUM_TEST_VALUES2 && !sent_end1 && !fifo_full(&p21->ports.data_in)) {
      fifo_enq(&p21->ports.data_in, msg_end());
      sent_end1 = 1;
      printf("[TESTBENCH] Cycle %d: Sent %d values\n", cyc, put1);
    }

    // Grid compute
    grid_tick_compute(grid);

    // Handle one token + one data per PMU per cycle
    handle_token(p11); handle_token(p21);
    if (!done0) done0 = handle_data_and_check(p11, &val0, NUM_TEST_VALUES1, "pmu[1][1]") == 2;
    if (!done1) done1 = handle_data_and_check(p21, &val1, NUM_TEST_VALUES2, "pmu[2][1]") == 2;

    printf("Done status: PMU1 %d/%d (%d), PMU2 %d/%d (%d) at cycle %d\n", val0, NUM_TEST_VALUES1, done0, val1, NUM_TEST_VALUES2, done1, cyc);

    // Grid commit
    grid_tick_commit(grid);

    if (done0 && done1) break;
  }

  // Print storage usage for entire grid
  printf("\n=== STORAGE USAGE REPORT ===\n");
  printf("Note: This is approximate usage at the end, because of pre-allocation of next sets.\n");
  for (int y = 0; y < NUM_PMUS; y++) {
      for (int x = 0; x < NUM_PMUS; x++) {
          PMU *pmu = grid_get(grid, x, y);
          if (PMU_GET(pmu, have_next_free)) {
            if (coords_eq(&PMU_GET(pmu, next_free).coords, &pmu->coords)) {
                pmu->space.free_set(pmu->space.ctx, PMU_GET(pmu, next_free.set));
            }
            // PMU_SET(pmu, have_next_free, false);
          }

          printf("PMU[%d,%d]:\n", x, y);

          // Count used sets and frames
          int used_sets = 0, total_sets = SETS;

          for (int s = 0; s < SETS; s++) {
              if (!pmu->mems.set_free[s]) { // Set is allocated
                  used_sets++;
                  printf("  Set %d: USED", s);
                  printf("\n");
              }
          }

          printf("  Summary: %d/%d sets used\n",
                 used_sets, total_sets);
          printf("  Free sets: %d\n",
                 total_sets - used_sets);
      }
  }
  printf("=== END STORAGE REPORT ===\n\n");

  if (val1 < NUM_TEST_VALUES2) printf("[TESTBENCH] Not all values were processed in PMU 2 at cycle %d\n", num_cycles);
  else if (val1 > NUM_TEST_VALUES2) printf("[TESTBENCH] More values were processed in PMU 2 than expected at cycle %d\n", num_cycles);
  if (val0 < NUM_TEST_VALUES1) printf("[TESTBENCH] Not all values were processed in PMU 1 at cycle %d\n", num_cycles);
  else if (val0 > NUM_TEST_VALUES1) printf("[TESTBENCH] More values were processed in PMU 1 than expected at cycle %d\n", num_cycles);

  grid_destroy(grid);
  return 0;
}

/* build:
   gcc -O2 -std=c11 -Wall -Wextra pmu.c grid.c test_pmu_grid2.c -o sim
*/
