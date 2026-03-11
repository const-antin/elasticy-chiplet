// grid.h -- Grid struct, TransitLink arrays, BDPI declarations
#pragma once
#include "pmu.h"

typedef struct {
    Fifo req_space;
    Fifo rsp_space;
    Fifo req_data;
    Fifo dealloc;
    Fifo upd;
} TransitLink;

typedef struct {
    PMU         pmu[NUM_PMUS_X][NUM_PMUS_Y];
    TransitLink transit[NUM_PMUS_X][NUM_PMUS_Y][DIRS];
} Grid;

void grid_init(Grid* g, int w, int h);
void grid_tick_deliver(Grid* g);
void grid_tick_compute(Grid* g);
void grid_tick_commit(Grid* g);
void grid_tick_route_noc(Grid* g);
Grid* c_pmu_get_grid(void);

// BDPI entry points
int  c_pmu_grid_create(int w, int h);
void c_pmu_tick_compute(void);
void c_pmu_tick_commit(void);
void c_pmu_tick(void);

// Bit#(64) on a 64-bit platform is passed as uint64_t by BDPI
int  c_pmu_can_put_data(int x, int y);
void c_pmu_attach_data(int x, int y, uint32_t tag, int32_t st,
                       uint64_t loc_bits, uint32_t dealloc, const Tile* tile);
int  c_pmu_data_accepted(int x, int y);

int  c_pmu_can_put_token(int x, int y);
void c_pmu_attach_token(int x, int y, uint32_t tag, int32_t st,
                        uint64_t loc_bits, uint32_t dealloc);
int  c_pmu_token_accepted(int x, int y);

int  c_pmu_has_dataout(int x, int y);
void c_pmu_get_dataout(unsigned int* result, int x, int y);
void c_pmu_ack_dataout(int x, int y);

int  c_pmu_has_tokenout(int x, int y);
void c_pmu_get_tokenout(unsigned int* result, int x, int y);
void c_pmu_deq_tokenout(int x, int y);

int  c_pmu_noc_can_put(int x, int y);
void c_pmu_noc_put(int x, int y, const unsigned int* bits);
int  c_pmu_noc_can_get(int x, int y);
void c_pmu_noc_get(unsigned int* result, int x, int y);

void c_pmu_reconfigure(unsigned int* result, int x, int y, int rank);
void c_pmu_restore(int x, int y, const unsigned int* state);
void c_pmu_set_rank(int x, int y, int rank);
