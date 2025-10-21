#pragma once
// All true registers (NOT large arrays). Add/remove here only.
#define PMU_REG_FIELDS(X)                    \
    X(bool, have_next_free)                  \
    X(bool, space_req_in_flight)             \
    X(bool, data_req_in_flight)              \
    X(bool, load_in_progress)                \
    X(bool, loading_for_neighbor)            \
    X(bool, free_space_needs_resp)           \
    X(uint16_t, num_space_reqs)              \
    X(uint16_t, num_space_rsps)              \
    X(uint16_t, free_space_response_dir)     \
    X(uint16_t, rr_space)                    \
    X(uint16_t, rr_store)                    \
    X(uint16_t, rr_load)                     \
    X(uint16_t, rr_reqdata)                  \
    X(uint16_t, rr_dealloc)                  \
    X(uint32_t, token_counter)               \
    X(LoadState, next_load_addr)             \
    X(LoadState, next_load_for_neighbor)     \
    X(StorageAddr, prev)                     \
    X(StorageAddr, next_free)                \
    X(StopToken, input_token_st)             \
    X(bool, off_chip_in_progress)            \
    X(bool, off_chip_ready)                  \
    X(uint16_t, off_chip_load_num_read)      \
    X(uint16_t, off_chip_load_num_total)     \
    X(uint16_t, off_chip_latency_counter)    \
