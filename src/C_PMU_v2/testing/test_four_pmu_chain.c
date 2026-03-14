// test_four_pmu_chain.c -- 4-PMU store-and-forward chain with reconfiguration
//
// Bufferize pattern: each PMU stores data, emits token, then we feed the
// token BACK to the same PMU to load the data out and forward it to the next PMU.
//
// Chain: PMU(0,0) -> PMU(1,0) -> PMU(0,1) -> PMU(1,1)
// Rank=1 at each hop. 8 tiles, last tile st=4 (peels off 1 per hop).

#include "../grid.h"
#include <stdio.h>
#include <assert.h>
#include <string.h>

#define NUM_TILES 8
#define NUM_PMUS  4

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

static int pmu_x[NUM_PMUS] = {0, 1, 0, 1};
static int pmu_y[NUM_PMUS] = {0, 0, 1, 1};

// Store N tiles into PMU, return token
static void store_tiles(int px, int py, int* vals, int* sts, int n,
                        StorageLocation* head_out, StopToken* st_out) {
    int next = 0;
    bool pending = false;
    bool got = false;

    for (int c = 0; c < 1000 && !got; ++c) {
        if (!pending && next < n) {
            if (c_pmu_can_put_data(px, py)) {
                Tile t = make_tile(vals[next]);
                c_pmu_attach_data(px, py, 0, sts[next], 0, 0, &t);
                pending = true;
            }
        }
        tick();
        if (pending && c_pmu_data_accepted(px, py)) {
            next++;
            pending = false;
        }
        if (c_pmu_has_tokenout(px, py)) {
            unsigned int tok[8] = {0};
            c_pmu_get_tokenout(tok, px, py);
            *head_out = unpack_loc(((uint64_t)tok[1]) | ((uint64_t)tok[2] << 32));
            st_out->st = (int8_t)(int32_t)tok[3];
            c_pmu_deq_tokenout(px, py);
            got = true;
        }
    }
    assert(next == n && "store_tiles: failed to store all tiles");
    assert(got && "store_tiles: no token emitted");
    for (int i = 0; i < 5; ++i) tick();
}

// Load tiles from PMU (feed token, drain data_out), return tiles
static int load_tiles(int px, int py, StorageLocation head, StopToken st,
                      bool dealloc, int* out_vals, int* out_sts, int max) {
    if (!c_pmu_can_put_token(px, py)) {
        for (int i = 0; i < 5; ++i) tick();
    }
    c_pmu_attach_token(px, py, 1, (int32_t)st.st, pack_loc(head), dealloc ? 1 : 0);

    int loaded = 0;
    for (int c = 0; c < 1000 && loaded < max; ++c) {
        tick();
        if (c_pmu_has_dataout(px, py)) {
            unsigned int res[32] = {0};
            c_pmu_get_dataout(res, px, py);
            Tile t;
            memcpy(&t, &res[5], sizeof(Tile));
            out_vals[loaded] = (int)t.word[0];
            out_sts[loaded] = (int32_t)res[3];
            c_pmu_ack_dataout(px, py);
            loaded++;
        }
    }
    for (int i = 0; i < 10; ++i) tick();
    return loaded;
}

// ========================================================================
// Phase 1: 4-hop store-and-forward chain
// ========================================================================
static void test_chain(void) {
    printf("=== Phase 1: 4-PMU store-and-forward chain ===\n");

    // Initial tile values and stop tokens
    int vals[NUM_TILES];
    int sts[NUM_TILES];
    for (int i = 0; i < NUM_TILES; ++i) {
        vals[i] = i + 1;
        sts[i] = (i == NUM_TILES - 1) ? NUM_PMUS : 0;  // last tile: st=4
    }

    // Hop through each PMU
    for (int hop = 0; hop < NUM_PMUS; ++hop) {
        int px = pmu_x[hop], py = pmu_y[hop];
        printf("  Hop %d: PMU(%d,%d) storing %d tiles...\n", hop, px, py, NUM_TILES);

        // Store
        StorageLocation head;
        StopToken tok_st;
        store_tiles(px, py, vals, sts, NUM_TILES, &head, &tok_st);
        printf("    Token: head=(%u,%u,s%u,i%u) st=%d\n",
               head.x, head.y, head.set, head.idx, tok_st.st);

        // In store-and-forward, stop token is reconstructed during load,
        // so it stays the same at each hop: original_st - rank
        int expected_st = NUM_PMUS - 1;  // 4 - 1 = 3 at every hop
        assert(tok_st.st == expected_st &&
               "Token stop token doesn't match expected value");

        // Load (with dealloc=true to free sets for next hop)
        int out_vals[NUM_TILES];
        int out_sts[NUM_TILES];
        int n = load_tiles(px, py, head, tok_st, true, out_vals, out_sts, NUM_TILES);
        printf("    Loaded %d tiles\n", n);
        assert(n == NUM_TILES);

        // Verify tile content
        for (int i = 0; i < NUM_TILES; ++i) {
            assert(out_vals[i] == i + 1 && "Tile content mismatch");
        }

        // The loaded tiles become the input for the next hop
        // The stop tokens are reconstructed by the load path
        for (int i = 0; i < NUM_TILES; ++i) {
            sts[i] = out_sts[i];
        }

        // Last tile reconstructed: rank + token_st = 1 + 3 = 4
        int expected_last_st = 1 + expected_st;  // = NUM_PMUS
        assert(out_sts[NUM_TILES - 1] == expected_last_st &&
               "Last tile reconstructed stop token mismatch");
        printf("    Last tile st=%d (expected %d) OK\n",
               out_sts[NUM_TILES - 1], expected_last_st);
    }

    printf("  Chain complete! All tiles verified through %d hops.\n", NUM_PMUS);
}

// ========================================================================
// Phase 2: Reconfigure mid-load
// ========================================================================
static void test_reconfig(void) {
    printf("\n=== Phase 2: Reconfigure test ===\n");

    // Fresh grid
    c_pmu_grid_create(2, 2);
    c_pmu_set_rank(0, 0, 1);

    // Store 8 tiles
    int vals[8], sts[8];
    for (int i = 0; i < 8; ++i) { vals[i] = i + 100; sts[i] = (i == 7) ? 1 : 0; }

    StorageLocation head;
    StopToken tok_st;
    store_tiles(0, 0, vals, sts, 8, &head, &tok_st);
    printf("  Stored 8 tiles on PMU(0,0), token st=%d\n", tok_st.st);

    // Start loading, drain 4 tiles
    c_pmu_attach_token(0, 0, 1, (int32_t)tok_st.st, pack_loc(head), 1);
    int drained = 0;
    for (int c = 0; c < 200; ++c) {
        tick();
        if (c_pmu_has_dataout(0, 0)) {
            unsigned int res[32] = {0};
            c_pmu_get_dataout(res, 0, 0);
            c_pmu_ack_dataout(0, 0);
            drained++;
            if (drained >= 4) break;
        }
    }
    printf("  Drained %d tiles before reconfigure\n", drained);

    // Reconfigure PMU(0,0) -- epoch++
    unsigned int reconfig_state[16];
    c_pmu_reconfigure(reconfig_state, 0, 0, 1);
    printf("  Reconfigured PMU(0,0)\n");

    // Drain for a while -- no stale data should appear
    for (int i = 0; i < 30; ++i) tick();
    int stale = 0;
    for (int c = 0; c < 30; ++c) {
        tick();
        if (c_pmu_has_dataout(0, 0)) {
            unsigned int res[32] = {0};
            c_pmu_get_dataout(res, 0, 0);
            c_pmu_ack_dataout(0, 0);
            stale++;
        }
    }
    printf("  Stale data after reconfig: %d (should be 0)\n", stale);
    assert(stale == 0 && "Stale data leaked after reconfigure!");

    printf("  Reconfig test PASSED\n");
}

int main(void) {
    printf("=== test_four_pmu_chain ===\n\n");
    c_pmu_grid_create(2, 2);
    c_pmu_set_rank(0, 0, 1);
    c_pmu_set_rank(1, 0, 1);
    c_pmu_set_rank(0, 1, 1);
    c_pmu_set_rank(1, 1, 1);

    test_chain();
    test_reconfig();

    printf("\n=== test_four_pmu_chain PASSED ===\n");
    return 0;
}
