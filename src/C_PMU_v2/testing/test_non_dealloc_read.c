// test_non_dealloc_read.c -- Non-deallocating reads: stream can be re-read
#include "../grid.h"
#include <stdio.h>
#include <assert.h>

#define NUM_TILES 8

static Tile make_tile(int val) {
    Tile t;
    for (int i = 0; i < TILE_SIZE * TILE_SIZE; ++i) t.word[i] = (uint16_t)val;
    return t;
}

static void tick(void) {
    c_pmu_tick_compute();
    c_pmu_tick_commit();
    c_pmu_tick();
}

static void store_tiles(int n, StorageLocation* head_out, StopToken* st_out) {
    int next = 0;
    bool pending = false;
    bool got = false;

    for (int c = 0; c < 300 && !got; ++c) {
        if (!pending && next < n) {
            int st = (next == n - 1) ? 1 : 0;
            Tile t = make_tile(next + 100);
            c_pmu_attach_data(0, 0, 0, st, 0, 0, &t);
            pending = true;
        }
        tick();
        if (pending && c_pmu_data_accepted(0, 0)) { next++; pending = false; }
        if (c_pmu_has_tokenout(0, 0)) {
            unsigned int tok[8] = {0};
            c_pmu_get_tokenout(tok, 0, 0);
            *head_out = unpack_loc(((uint64_t)tok[1]) | ((uint64_t)tok[2] << 32));
            st_out->st = (int8_t)(int32_t)tok[3];
            c_pmu_deq_tokenout(0, 0);
            got = true;
        }
    }
    assert(next == n && got);
    for (int i = 0; i < 5; ++i) tick();
}

static int load_tiles(StorageLocation head, StopToken st, bool dealloc, int* vals, int max) {
    c_pmu_attach_token(0, 0, 1, (int32_t)st.st, pack_loc(head), dealloc ? 1 : 0);
    int loaded = 0;
    for (int c = 0; c < 300 && loaded < max; ++c) {
        tick();
        if (c_pmu_has_dataout(0, 0)) {
            unsigned int res[32] = {0};
            c_pmu_get_dataout(res, 0, 0);
            Tile t; memcpy(&t, &res[5], sizeof(Tile));
            vals[loaded] = (int)t.word[0];
            c_pmu_ack_dataout(0, 0);
            loaded++;
        }
    }
    for (int i = 0; i < 10; ++i) tick();
    return loaded;
}

int main(void) {
    printf("=== test_non_dealloc_read ===\n");
    c_pmu_grid_create(1, 1);

    StorageLocation head;
    StopToken st;
    store_tiles(NUM_TILES, &head, &st);
    printf("Stored %d tiles, head=(%u,%u,s%u,i%u)\n",
           NUM_TILES, head.x, head.y, head.set, head.idx);

    // Read 1: non-deallocating
    int vals1[NUM_TILES];
    int n1 = load_tiles(head, st, false, vals1, NUM_TILES);
    printf("Read 1 (non-dealloc): got %d tiles\n", n1);
    assert(n1 == NUM_TILES);
    for (int i = 0; i < NUM_TILES; ++i)
        assert(vals1[i] == i + 100);

    // Read 2: non-deallocating again (same data should be there)
    int vals2[NUM_TILES];
    int n2 = load_tiles(head, st, false, vals2, NUM_TILES);
    printf("Read 2 (non-dealloc): got %d tiles\n", n2);
    assert(n2 == NUM_TILES);
    for (int i = 0; i < NUM_TILES; ++i)
        assert(vals2[i] == i + 100);

    // Read 3: deallocating (frees the sets)
    int vals3[NUM_TILES];
    int n3 = load_tiles(head, st, true, vals3, NUM_TILES);
    printf("Read 3 (dealloc): got %d tiles\n", n3);
    assert(n3 == NUM_TILES);
    for (int i = 0; i < NUM_TILES; ++i)
        assert(vals3[i] == i + 100);

    printf("=== test_non_dealloc_read PASSED ===\n");
    return 0;
}
