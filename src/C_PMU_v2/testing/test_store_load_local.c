// test_store_load_local.c -- Basic store and load on single PMU
#include "../grid.h"
#include <stdio.h>
#include <stdlib.h>
#include <assert.h>

#define NUM_TILES 12

static Tile make_tile(int val) {
    Tile t;
    for (int i = 0; i < TILE_SIZE * TILE_SIZE; ++i)
        t.word[i] = (uint16_t)val;
    return t;
}

static void tick(void) {
    c_pmu_tick_compute();
    c_pmu_tick_commit();
    c_pmu_tick();
}

static void attach_tile(int idx, int num_tiles) {
    int st_val = (idx == num_tiles - 1) ? 1 : 0;
    Tile t = make_tile(idx + 1);
    c_pmu_attach_data(0, 0, 0, st_val, 0, 0, &t);
}

int main(void) {
    printf("=== test_store_load_local ===\n");
    c_pmu_grid_create(1, 1);

    // ------ Phase 1: Store ------
    printf("--- Storing %d tiles ---\n", NUM_TILES);
    int next_to_store = 0;
    bool data_pending = false;
    bool got_token = false;
    StorageLocation token_head = {0};
    StopToken token_st = {0};

    for (int cycle = 0; cycle < 300 && !got_token; ++cycle) {
        // Attach data if no data currently pending
        if (!data_pending && next_to_store < NUM_TILES) {
            attach_tile(next_to_store, NUM_TILES);
            data_pending = true;
        }

        tick();

        // Check if data was accepted
        if (data_pending && c_pmu_data_accepted(0, 0)) {
            next_to_store++;
            data_pending = false;
        }

        // Check for token
        if (c_pmu_has_tokenout(0, 0) && !got_token) {
            unsigned int tok[8] = {0};
            c_pmu_get_tokenout(tok, 0, 0);
            uint64_t loc_bits = ((uint64_t)tok[1]) | ((uint64_t)tok[2] << 32);
            token_head = unpack_loc(loc_bits);
            token_st.st = (int8_t)(int32_t)tok[3];
            c_pmu_deq_tokenout(0, 0);
            got_token = true;
            printf("Got token: head=(%u,%u,s%u,i%u) st=%d\n",
                   token_head.x, token_head.y, token_head.set, token_head.idx,
                   token_st.st);
        }
    }

    printf("Tiles stored: %d / %d\n", next_to_store, NUM_TILES);
    assert(next_to_store == NUM_TILES && "Failed to store all tiles");
    assert(got_token && "Failed to get token");

    for (int i = 0; i < 5; ++i) tick();

    // ------ Phase 2: Load with dealloc=true ------
    printf("--- Loading tiles back (dealloc=true) ---\n");
    c_pmu_attach_token(0, 0, 1, (int32_t)token_st.st,
                       pack_loc(token_head), 1);

    int tiles_loaded = 0;
    int loaded_vals[NUM_TILES];
    int loaded_st_vals[NUM_TILES];

    for (int cycle = 0; cycle < 300 && tiles_loaded < NUM_TILES; ++cycle) {
        tick();

        if (c_pmu_has_dataout(0, 0)) {
            unsigned int res[32] = {0};
            c_pmu_get_dataout(res, 0, 0);

            Tile t;
            memcpy(&t, &res[5], sizeof(Tile));
            loaded_vals[tiles_loaded] = (int)t.word[0];
            loaded_st_vals[tiles_loaded] = (int32_t)res[3];
            c_pmu_ack_dataout(0, 0);
            tiles_loaded++;
        }
    }

    printf("Tiles loaded: %d / %d\n", tiles_loaded, NUM_TILES);
    assert(tiles_loaded == NUM_TILES && "Failed to load all tiles");

    // ------ Phase 3: Verify ------
    printf("--- Verifying ---\n");
    int errors = 0;
    for (int i = 0; i < NUM_TILES; ++i) {
        if (loaded_vals[i] != i + 1) {
            fprintf(stderr, "FAIL: tile %d val=%d expected=%d\n", i, loaded_vals[i], i + 1);
            errors++;
        }
    }
    if (loaded_st_vals[NUM_TILES - 1] != 1) {
        fprintf(stderr, "FAIL: last tile st=%d expected=1\n", loaded_st_vals[NUM_TILES - 1]);
        errors++;
    }

    if (errors > 0) {
        fprintf(stderr, "%d errors found\n", errors);
        return 1;
    }

    for (int i = 0; i < 10; ++i) tick();

    printf("All %d tiles verified correctly!\n", NUM_TILES);
    printf("=== test_store_load_local PASSED ===\n");
    return 0;
}
