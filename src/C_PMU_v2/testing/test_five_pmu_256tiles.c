// test_five_pmu_256tiles.c -- 5-hop pipeline, 256 tiles, BFS spill + off-chip
//
// With SETS=4, FRPS=4 each PMU holds 16 tiles locally.
// 256 tiles forces BFS space allocation to neighbors and off-chip fallback.
// Tests the full allocation hierarchy under pressure.

#include "../grid.h"
#include <stdio.h>
#include <stdlib.h>
#include <assert.h>
#include <string.h>

#define NUM_TILES 256
#define RANK      1

extern Grid* c_pmu_get_grid(void);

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

static void store_into(int px, int py, int* vals, int* sts, int n,
                       StorageLocation* head, StopToken* tok_st) {
    int next = 0;
    bool pending = false, got = false;
    for (int c = 0; c < 200000 && !got; ++c) {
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
    if (next < n) {
        fprintf(stderr, "store_into PMU(%d,%d): only stored %d/%d tiles\n", px, py, next, n);
    }
    assert(next == n && "store: failed to store all tiles");
    assert(got && "store: no token emitted");
    for (int i = 0; i < 10; ++i) tick();
}

static int load_from(int px, int py, StorageLocation head, StopToken st,
                     bool dealloc, int* out_vals, int* out_sts, int max) {
    while (!c_pmu_can_put_token(px, py)) tick();
    c_pmu_attach_token(px, py, 1, (int32_t)st.st, pack_loc(head), dealloc ? 1 : 0);
    int loaded = 0;
    for (int c = 0; c < 200000 && loaded < max; ++c) {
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
    printf("=== test_five_pmu_256tiles: 5 hops, 256 tiles, BFS+offchip ===\n\n");
    c_pmu_grid_create(2, 2);
    c_pmu_set_rank(0, 0, RANK);
    c_pmu_set_rank(1, 0, RANK);
    c_pmu_set_rank(0, 1, RANK);
    c_pmu_set_rank(1, 1, RANK);

    int chain_x[] = {0, 1, 0, 1};
    int chain_y[] = {0, 0, 1, 1};

    int* vals = (int*)malloc(NUM_TILES * sizeof(int));
    int* sts  = (int*)malloc(NUM_TILES * sizeof(int));
    int* out_vals = (int*)malloc(NUM_TILES * sizeof(int));
    int* out_sts  = (int*)malloc(NUM_TILES * sizeof(int));
    assert(vals && sts && out_vals && out_sts);

    for (int i = 0; i < NUM_TILES; ++i) {
        vals[i] = i + 1;
        sts[i] = (i == NUM_TILES - 1) ? 5 : 0;
    }

    // ---- Hops 1-4 ----
    for (int hop = 0; hop < 4; ++hop) {
        int px = chain_x[hop], py = chain_y[hop];
        printf("Hop %d: PMU(%d,%d) -- storing %d tiles...\n", hop + 1, px, py, NUM_TILES);

        StorageLocation head;
        StopToken tok_st;
        store_into(px, py, vals, sts, NUM_TILES, &head, &tok_st);
        printf("  Token: head=(%u,%u,s%u,i%u) st=%d kind=%d\n",
               head.x, head.y, head.set, head.idx, tok_st.st, head.kind);

        int n = load_from(px, py, head, tok_st, true, out_vals, out_sts, NUM_TILES);
        printf("  Loaded %d tiles\n", n);
        assert(n == NUM_TILES && "load: didn't get all tiles back");

        int errors = 0;
        for (int i = 0; i < NUM_TILES; ++i) {
            if (out_vals[i] != i + 1) {
                if (errors < 5)
                    fprintf(stderr, "  MISMATCH at tile %d: got %d expected %d\n",
                            i, out_vals[i], i + 1);
                errors++;
            }
            sts[i] = out_sts[i];
        }
        if (errors > 0) {
            fprintf(stderr, "  %d tile mismatches at hop %d!\n", errors, hop + 1);
            return 1;
        }
        printf("  All tiles verified OK\n");
    }

    // ---- Reconfigure PMU(0,0) for hop 5 ----
    printf("\nReconfiguring PMU(0,0) for hop 5...\n");
    unsigned int reconfig_state[16];
    c_pmu_reconfigure(reconfig_state, 0, 0, RANK);
    for (int i = 0; i < 10; ++i) tick();

    printf("Hop 5: PMU(0,0) (reconfigured)\n");
    StorageLocation head5;
    StopToken tok_st5;
    store_into(0, 0, vals, sts, NUM_TILES, &head5, &tok_st5);
    printf("  Token: head=(%u,%u,s%u,i%u) st=%d kind=%d\n",
           head5.x, head5.y, head5.set, head5.idx, tok_st5.st, head5.kind);

    int n5 = load_from(0, 0, head5, tok_st5, true, out_vals, out_sts, NUM_TILES);
    printf("  Loaded %d tiles\n", n5);
    assert(n5 == NUM_TILES);

    int errors = 0;
    for (int i = 0; i < NUM_TILES; ++i) {
        if (out_vals[i] != i + 1) {
            if (errors < 5)
                fprintf(stderr, "  MISMATCH at tile %d: got %d expected %d\n",
                        i, out_vals[i], i + 1);
            errors++;
        }
    }
    if (errors > 0) {
        fprintf(stderr, "  %d tile mismatches at hop 5!\n", errors);
        return 1;
    }

    printf("  All tiles verified OK\n");
    printf("\nAll %d tiles verified through 5 hops (BFS spill + off-chip)!\n", NUM_TILES);

    free(vals); free(sts); free(out_vals); free(out_sts);
    printf("\n=== test_five_pmu_256tiles PASSED ===\n");
    return 0;
}
