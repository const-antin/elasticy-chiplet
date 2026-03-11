// test_multi_stream.c -- multiple streams, deallocation, set reuse
#include "../grid.h"
#include <stdio.h>
#include <assert.h>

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

static void store_stream(int base_val, int n,
                         StorageLocation* head_out, StopToken* st_out) {
    int next = 0;
    bool pending = false, got = false;
    for (int c = 0; c < 300 && !got; ++c) {
        if (!pending && next < n) {
            int st = (next == n - 1) ? 1 : 0;
            Tile t = make_tile(base_val + next);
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

static int load_and_drain(StorageLocation head, StopToken st, bool dealloc,
                          int* vals, int max) {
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
    printf("=== test_multi_stream ===\n");
    // SETS=4, FRPS=4 -> 16 frames total
    c_pmu_grid_create(1, 1);

    // Stream A: 8 tiles (uses 2 sets)
    StorageLocation head_a; StopToken st_a;
    store_stream(1000, 8, &head_a, &st_a);
    printf("Stream A: 8 tiles, head=s%u\n", head_a.set);

    // Stream B: 4 tiles (uses 1 set)
    StorageLocation head_b; StopToken st_b;
    store_stream(2000, 4, &head_b, &st_b);
    printf("Stream B: 4 tiles, head=s%u\n", head_b.set);

    // At this point, 3 of 4 sets are used (A uses 2, B uses 1)
    // Load A with dealloc=true -> frees 2 sets
    int vals_a[8];
    int na = load_and_drain(head_a, st_a, true, vals_a, 8);
    printf("Loaded stream A: %d tiles\n", na);
    assert(na == 8);
    for (int i = 0; i < 8; ++i)
        assert(vals_a[i] == 1000 + i);

    // Now stream A's 2 sets are freed. Store stream C (should reuse them)
    StorageLocation head_c; StopToken st_c;
    store_stream(3000, 8, &head_c, &st_c);
    printf("Stream C: 8 tiles, head=s%u (should reuse freed sets)\n", head_c.set);

    // Load B, verify
    int vals_b[4];
    int nb = load_and_drain(head_b, st_b, true, vals_b, 4);
    printf("Loaded stream B: %d tiles\n", nb);
    assert(nb == 4);
    for (int i = 0; i < 4; ++i)
        assert(vals_b[i] == 2000 + i);

    // Load C, verify
    int vals_c[8];
    int nc = load_and_drain(head_c, st_c, true, vals_c, 8);
    printf("Loaded stream C: %d tiles\n", nc);
    assert(nc == 8);
    for (int i = 0; i < 8; ++i)
        assert(vals_c[i] == 3000 + i);

    printf("=== test_multi_stream PASSED ===\n");
    return 0;
}
