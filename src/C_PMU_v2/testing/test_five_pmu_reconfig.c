// test_five_pmu_reconfig.c -- 5-hop pipeline using only 4 physical PMUs
//
// Topology: 2x2 grid (4 PMUs)
//   PMU(0,0), PMU(1,0), PMU(0,1), PMU(1,1)
//
// Phase 1: Store-and-forward through all 4 PMUs
//   Reader -> PMU(0,0) -> PMU(1,0) -> PMU(0,1) -> PMU(1,1)
//
// Phase 2: Reconfigure PMU(0,0) to act as PMU #5
//   - Save PMU(1,1)'s state (it holds the data after hop 4)
//   - Reconfigure PMU(0,0): epoch++, new rank
//   - Feed PMU(1,1)'s output into PMU(0,0) for the 5th hop
//   - Verify all tiles come out correctly after 5 hops
//
// This tests: 4-hop chain + reconfiguration to reuse a PMU as a 5th stage.

#include "../grid.h"
#include <stdio.h>
#include <assert.h>
#include <string.h>

#define NUM_TILES 8
#define RANK      1

extern Grid* c_pmu_get_grid(void);

static Tile make_tile(int val) {
    Tile t;
    for (int i = 0; i < TILE_SIZE * TILE_SIZE; ++i)
        t.word[i] = (uint16_t)val;
    return t;
}

static void tick(void) {
    c_pmu_tick_compute();
    c_pmu_tick_commit();
    Grid* g = c_pmu_get_grid();
    if (g) grid_tick_route_noc(g);
    c_pmu_tick();
}

// Store tiles into a PMU, get token back
static void store_into(int px, int py, int* vals, int* sts, int n,
                       StorageLocation* head, StopToken* tok_st) {
    int next = 0;
    bool pending = false, got = false;
    for (int c = 0; c < 1000 && !got; ++c) {
        if (!pending && next < n && c_pmu_can_put_data(px, py)) {
            Tile t = make_tile(vals[next]);
            c_pmu_attach_data(px, py, 0, sts[next], 0, 0, &t);
            pending = true;
        }
        tick();
        if (pending && c_pmu_data_accepted(px, py)) { next++; pending = false; }
        if (c_pmu_has_tokenout(px, py)) {
            unsigned int tok[8] = {0};
            c_pmu_get_tokenout(tok, px, py);
            *head = unpack_loc(((uint64_t)tok[1]) | ((uint64_t)tok[2] << 32));
            tok_st->st = (int8_t)(int32_t)tok[3];
            c_pmu_deq_tokenout(px, py);
            got = true;
        }
    }
    assert(next == n && got);
    for (int i = 0; i < 5; ++i) tick();
}

// Load from a PMU (feed token, drain data_out)
static int load_from(int px, int py, StorageLocation head, StopToken st,
                     bool dealloc, int* out_vals, int* out_sts, int max) {
    while (!c_pmu_can_put_token(px, py)) tick();
    c_pmu_attach_token(px, py, 1, (int32_t)st.st, pack_loc(head), dealloc ? 1 : 0);
    int loaded = 0;
    for (int c = 0; c < 1000 && loaded < max; ++c) {
        tick();
        if (c_pmu_has_dataout(px, py)) {
            unsigned int res[32] = {0};
            c_pmu_get_dataout(res, px, py);
            Tile t; memcpy(&t, &res[5], sizeof(Tile));
            out_vals[loaded] = (int)t.word[0];
            out_sts[loaded] = (int32_t)res[3];
            c_pmu_ack_dataout(px, py);
            loaded++;
        }
    }
    for (int i = 0; i < 10; ++i) tick();
    return loaded;
}

int main(void) {
    printf("=== test_five_pmu_reconfig: 5 hops on 4 physical PMUs ===\n\n");
    c_pmu_grid_create(2, 2);
    c_pmu_set_rank(0, 0, RANK);
    c_pmu_set_rank(1, 0, RANK);
    c_pmu_set_rank(0, 1, RANK);
    c_pmu_set_rank(1, 1, RANK);

    int chain_x[] = {0, 1, 0, 1};
    int chain_y[] = {0, 0, 1, 1};

    // Initial tile data
    int vals[NUM_TILES], sts[NUM_TILES];
    for (int i = 0; i < NUM_TILES; ++i) {
        vals[i] = i + 1;
        sts[i] = (i == NUM_TILES - 1) ? 5 : 0;  // st=5 for 5 total hops
    }

    // ---- Hops 1-4: store-and-forward through all 4 PMUs ----
    for (int hop = 0; hop < 4; ++hop) {
        int px = chain_x[hop], py = chain_y[hop];
        printf("Hop %d: PMU(%d,%d)\n", hop + 1, px, py);

        StorageLocation head;
        StopToken tok_st;
        store_into(px, py, vals, sts, NUM_TILES, &head, &tok_st);
        printf("  Stored -> token st=%d\n", tok_st.st);

        int out_vals[NUM_TILES], out_sts[NUM_TILES];
        int n = load_from(px, py, head, tok_st, true, out_vals, out_sts, NUM_TILES);
        assert(n == NUM_TILES);

        for (int i = 0; i < NUM_TILES; ++i) {
            assert(out_vals[i] == i + 1 && "Tile content corrupted");
            sts[i] = out_sts[i];
        }
        printf("  Loaded %d tiles, last st=%d\n", n, out_sts[NUM_TILES - 1]);
    }

    printf("\nAfter 4 hops, last tile st=%d\n", sts[NUM_TILES - 1]);

    // ---- Reconfigure PMU(0,0) for hop 5 ----
    printf("\nReconfiguring PMU(0,0) for hop 5...\n");

    // Reconfigure PMU(0,0): epoch++, set new rank
    unsigned int reconfig_state[16];
    c_pmu_reconfigure(reconfig_state, 0, 0, RANK);
    printf("  PMU(0,0) reconfigured (epoch incremented)\n");

    // Let things settle
    for (int i = 0; i < 10; ++i) tick();

    // ---- Hop 5: store-and-forward through reconfigured PMU(0,0) ----
    printf("\nHop 5: PMU(0,0) (reconfigured)\n");

    StorageLocation head5;
    StopToken tok_st5;
    store_into(0, 0, vals, sts, NUM_TILES, &head5, &tok_st5);
    printf("  Stored -> token st=%d\n", tok_st5.st);

    int final_vals[NUM_TILES], final_sts[NUM_TILES];
    int n5 = load_from(0, 0, head5, tok_st5, true, final_vals, final_sts, NUM_TILES);
    assert(n5 == NUM_TILES);

    // ---- Verify final output ----
    printf("\n--- Final verification after 5 hops ---\n");
    int errors = 0;
    for (int i = 0; i < NUM_TILES; ++i) {
        if (final_vals[i] != i + 1) {
            fprintf(stderr, "FAIL: tile %d val=%d expected=%d\n",
                    i, final_vals[i], i + 1);
            errors++;
        }
    }

    // Each hop reconstructs st = rank + token_st. With rank=1 and
    // store-and-forward loopback, the st stays the same through all hops.
    // The last tile should have the same reconstructed st at every hop.
    printf("Last tile final st=%d\n", final_sts[NUM_TILES - 1]);

    if (errors > 0) {
        fprintf(stderr, "%d errors!\n", errors);
        return 1;
    }

    printf("All %d tiles verified through 5 hops (4 PMUs + 1 reconfigured)!\n", NUM_TILES);
    printf("\n=== test_five_pmu_reconfig PASSED ===\n");
    return 0;
}
