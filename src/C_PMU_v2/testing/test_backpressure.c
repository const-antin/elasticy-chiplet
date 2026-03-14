// test_backpressure.c -- Store/load with arbitrary backpressure on all ports
//
// Introduces randomized stalls on:
//   - data_in: skip attaching data on random cycles
//   - data_out: skip acking output on random cycles
//   - token_out: skip dequeuing token on random cycles
//   - token_in: delay feeding token back
//
// This catches bugs where the PMU assumes every cycle makes progress,
// or where internal state corrupts under stall conditions.

#include "../grid.h"
#include <stdio.h>
#include <stdlib.h>
#include <assert.h>
#include <string.h>

#define NUM_TILES 64
#define RANK      1

extern Grid* c_pmu_get_grid(void);

static uint32_t rng_state = 12345;
static uint32_t rng(void) {
    rng_state ^= rng_state << 13;
    rng_state ^= rng_state >> 17;
    rng_state ^= rng_state << 5;
    return rng_state;
}

static bool maybe(int percent) {
    return (rng() % 100) < (uint32_t)percent;
}

static Tile make_tile(int val) {
    Tile t;
    for (int i = 0; i < TILE_SIZE * TILE_SIZE; ++i)
        t.word[i] = (uint16_t)(val & 0xFFFF);
    return t;
}

static void tick(void) {
    c_pmu_tick_compute();
    c_pmu_tick_commit();
    Grid* g = c_pmu_get_grid();
    if (g) grid_tick_route_noc(g);
    c_pmu_tick();
}

// Store with random backpressure on data_in (skip attach with some probability)
static void store_bp(int px, int py, int* vals, int* sts, int n,
                     int bp_pct, StorageLocation* head, StopToken* tok_st) {
    int next = 0;
    bool pending = false, got = false;
    for (int c = 0; c < 50000 && !got; ++c) {
        // Random backpressure: skip attaching data
        bool allow_attach = maybe(100 - bp_pct);
        if (!pending && next < n && allow_attach && c_pmu_can_put_data(px, py)) {
            Tile t = make_tile(vals[next]);
            c_pmu_attach_data(px, py, 0, sts[next], 0, 0, &t);
            pending = true;
        }
        tick();
        if (pending && c_pmu_data_accepted(px, py)) { next++; pending = false; }

        // Random backpressure on token_out: delay dequeuing
        if (c_pmu_has_tokenout(px, py) && !got) {
            if (maybe(100 - bp_pct)) {
                unsigned int tok[8] = {0};
                c_pmu_get_tokenout(tok, px, py);
                *head = unpack_loc(((uint64_t)tok[1]) | ((uint64_t)tok[2] << 32));
                tok_st->st = (int8_t)(int32_t)tok[3];
                c_pmu_deq_tokenout(px, py);
                got = true;
            }
        }
    }
    assert(next == n && "store_bp: failed to store all tiles");
    assert(got && "store_bp: no token emitted");
    for (int i = 0; i < 30; ++i) tick();
}

// Load with random backpressure on data_out (skip ack with some probability)
static int load_bp(int px, int py, StorageLocation head, StopToken st,
                   bool dealloc, int bp_pct, int* out_vals, int* out_sts, int max) {
    // Random delay before attaching token
    int delay = rng() % 20;
    for (int i = 0; i < delay; ++i) tick();

    while (!c_pmu_can_put_token(px, py)) tick();
    c_pmu_attach_token(px, py, 1, (int32_t)st.st, pack_loc(head), dealloc ? 1 : 0);

    int loaded = 0;
    for (int c = 0; c < 50000 && loaded < max; ++c) {
        tick();
        if (c_pmu_has_dataout(px, py)) {
            // Random backpressure: delay ack
            if (maybe(100 - bp_pct)) {
                unsigned int res[32] = {0};
                c_pmu_get_dataout(res, px, py);
                Tile t; memcpy(&t, &res[5], sizeof(Tile));
                out_vals[loaded] = (int)t.word[0];
                out_sts[loaded] = (int32_t)res[3];
                c_pmu_ack_dataout(px, py);
                loaded++;
            }
        }
    }
    // Generous settle time to drain all in-flight MSG_DEALLOCs via TransitLinks
    for (int i = 0; i < 50; ++i) tick();
    return loaded;
}

static void run_test(const char* name, int bp_pct, int num_hops) {
    printf("--- %s (backpressure=%d%%, hops=%d, tiles=%d) ---\n",
           name, bp_pct, num_hops, NUM_TILES);

    c_pmu_grid_create(2, 2);
    c_pmu_set_rank(0, 0, RANK);
    c_pmu_set_rank(1, 0, RANK);
    c_pmu_set_rank(0, 1, RANK);
    c_pmu_set_rank(1, 1, RANK);

    int chain_x[] = {0, 1, 0, 1};
    int chain_y[] = {0, 0, 1, 1};

    int vals[NUM_TILES], sts[NUM_TILES];
    int out_vals[NUM_TILES], out_sts[NUM_TILES];
    for (int i = 0; i < NUM_TILES; ++i) {
        vals[i] = i + 1;
        sts[i] = (i == NUM_TILES - 1) ? num_hops : 0;
    }

    for (int hop = 0; hop < num_hops; ++hop) {
        int px = chain_x[hop % 4], py = chain_y[hop % 4];

        // Reconfigure if reusing a PMU
        if (hop >= 4) {
            unsigned int reconfig_state[16];
            c_pmu_reconfigure(reconfig_state, px, py, RANK);
            for (int i = 0; i < 5; ++i) tick();
        }

        StorageLocation head;
        StopToken tok_st;
        store_bp(px, py, vals, sts, NUM_TILES, bp_pct, &head, &tok_st);

        int n = load_bp(px, py, head, tok_st, true, bp_pct, out_vals, out_sts, NUM_TILES);
        assert(n == NUM_TILES && "load_bp: didn't get all tiles");

        for (int i = 0; i < NUM_TILES; ++i) {
            if (out_vals[i] != i + 1) {
                fprintf(stderr, "FAIL at hop %d tile %d: got %d expected %d\n",
                        hop, i, out_vals[i], i + 1);
                exit(1);
            }
            sts[i] = out_sts[i];
        }
        printf("  Hop %d: PMU(%d,%d) OK\n", hop + 1, px, py);
    }
    printf("  %s PASSED\n\n", name);
}

int main(void) {
    printf("=== test_backpressure ===\n\n");

    // Light backpressure (20% stall), 2 hops
    run_test("light_bp_2hop", 20, 2);

    // Heavy backpressure (50% stall), 4 hops
    run_test("heavy_bp_4hop", 50, 4);

    // Extreme backpressure (80% stall), 3 hops
    run_test("extreme_bp_3hop", 80, 3);

    // Heavy backpressure with reconfiguration (5 hops on 4 PMUs)
    run_test("heavy_bp_5hop_reconfig", 50, 5);

    // Near-total backpressure (95% stall), 2 hops
    run_test("brutal_bp_2hop", 95, 2);

    // Near-total backpressure (95% stall), 4 hops
    run_test("brutal_bp_4hop", 95, 4);

    // Near-total with reconfig
    run_test("brutal_bp_5hop_reconfig", 95, 5);

    printf("=== test_backpressure PASSED ===\n");
    return 0;
}
