// test_pmu_grid_from_bsv.c
#include <stdio.h>
#include <string.h>
#include "pmu.h"  // PMU, Message, enums, TILE_SIZE, NUM_PMUS, etc.

// Opaque grid API
typedef struct Grid Grid;
Grid* grid_create(void);
void  grid_destroy(Grid*);
PMU*  grid_get(Grid*, int x, int y);
void  grid_tick_compute(Grid*);
void  grid_tick_commit(Grid*);

// -------------------- Test params (from BSV) --------------------
#define NUM_TEST_VALUES 40
#define NUM_ENTRIES     1   // not used by this test (present in BSV)
#define ENTRY_SIZE      4   // not used by this test (present in BSV)

// -------------------- Helpers --------------------
static TaggedTile testValues(unsigned i) {
  TaggedTile out; memset(&out, 0, sizeof(out));
  // StopToken per BSV: i==3 -> 1, i==NUM_TEST_VALUES-1 -> 2, else 0
  StopToken token = (StopToken){0};
  if (i == 3) token = (StopToken){1};
  if (i == NUM_TEST_VALUES - 1) token = (StopToken){2};
  out.st = token;

  // Payload: for k,l in [0..TILE_SIZE): mat[k][l] = (TILE_SIZE^2)*i + TILE_SIZE*k + l
  // Flattened row-major into Tile
  const unsigned tile_size = TILE_SIZE;
  const unsigned tile_words = tile_size * tile_size;
  const unsigned base = tile_words * i;
  for (unsigned k = 0; k < tile_size; ++k) {
    for (unsigned l = 0; l < tile_size; ++l) {
      unsigned idx = k * tile_size + l;
      // Assumes Tile exposes .word[] of Scalar-compatible elements
      out.t.word[idx] = base + idx;
    }
  }
  return out;
}

static void handle_token(PMU* p) {
  Message m;
  if (!fifo_peek(&p->token_out, &m)) return;
  if (m.tag == MSG_TOKEN) {
    fifo_deq(&p->token_out, &m);
    printf("[TESTBENCH] Got token %u %d %u\n", m.tk.id, (int)m.tk.deallocate, ST_VAL(m.tk.st));
    // Echo back with deallocate = false, keep same stop token
    fifo_enq(&p->token_in, (Message){ .tag=MSG_TOKEN,
                                      .tk={ .id=m.tk.id, .deallocate=false, .st=m.tk.st }});
  } else if (m.tag == MSG_END) {
    fifo_deq(&p->token_out, &m);
    printf("[TESTBENCH] End token received in token out\n");
    fifo_enq(&p->token_in, (Message){ .tag=MSG_END });
  }
}

static int handle_data_and_check(PMU* p, unsigned* valIdx) {
  Message v;
  if (!fifo_peek(&p->data_out, &v)) return 0;
  if (v.tag == MSG_DATA) {
    fifo_deq(&p->data_out, &v);
    TaggedTile exp = testValues(*valIdx);
    (*valIdx)++;
    if (tile_eq(&v.data.t, &exp.t) && stoptoken_eq(&v.data.st, &exp.st))
      printf("[TESTBENCH] PASSED: Expected st=%u, Got st=%u\n", ST_VAL(exp.st), ST_VAL(v.data.st));
    else
      printf("[TESTBENCH] FAILED: Expected st=%u, Got st=%u\n", ST_VAL(exp.st), ST_VAL(v.data.st));
  } else if (v.tag == MSG_END) {
    fifo_deq(&p->data_out, &v);
    printf("[TESTBENCH] End token received\n");
    return 1;
  }
  return 0;
}

// -------------------- Main --------------------
int main(void) {
  Grid* grid = grid_create();
  if (!grid) { fprintf(stderr, "alloc failed\n"); return 1; }
  printf("[GRID] Created %dx%d PMU grid\n", NUM_PMUS, NUM_PMUS);

  PMU* p11 = grid_get(grid, 1, 1);

  unsigned putIdx = 0, valIdx = 0;
  int sent_end = 0, done = 0;

  printf("[TESTBENCH] Starting test, sending %d values\n", NUM_TEST_VALUES);
  for (int cyc = 0; cyc < 50000; ++cyc) {
    // Drive inputs: NUM_TEST_VALUES data then an End token
    if (putIdx < NUM_TEST_VALUES && !fifo_full(&p11->data_in)) {
      TaggedTile tv = testValues(putIdx);
      fifo_enq(&p11->data_in, (Message){ .tag=MSG_DATA, .data={ tv.t, tv.st }});
      putIdx++;
    } else if (putIdx == NUM_TEST_VALUES && !sent_end && !fifo_full(&p11->data_in)) {
      fifo_enq(&p11->data_in, (Message){ .tag=MSG_END });
      sent_end = 1;
      printf("[TESTBENCH] Cycle %d: Sent %d values\n", cyc, putIdx);
    }
    grid_tick_compute(grid);
    // Handle one token + one data per cycle (like BSV rules)
    handle_token(p11);
    if (!done) done = handle_data_and_check(p11, &valIdx);
    grid_tick_commit(grid);
    if (done) {
      printf("All tests completed at cycle %u\n", p11->cycle);
      break;
    }
  }

  if (valIdx < NUM_TEST_VALUES) printf("[TESTBENCH] Not all values were processed in %d cycles\n", 50000);
  else if (valIdx > NUM_TEST_VALUES) printf("[TESTBENCH] More values processed than expected\n");

  grid_destroy(grid);
  return 0;
}

/* build:
   gcc -O2 -std=c11 -Wall -Wextra pmu.c grid.c test_pmu_grid_from_bsv.c -o sim
*/
