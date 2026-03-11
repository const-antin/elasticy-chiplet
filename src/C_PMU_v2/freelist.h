// freelist.h -- bit-vector based set free list
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include "common_types.h"

// Max capacity is whichever is larger: on-chip SETS or off-chip SETS
#define FREELIST_MAX_SETS ((SETS_C > OFFCHIP_SETS_C) ? SETS_C : OFFCHIP_SETS_C)

typedef struct {
    bool free[FREELIST_MAX_SETS];
    int  capacity;
    int  num_free;
} SetFreeList;

static inline void freelist_init(SetFreeList* fl, int num_sets) {
    assert(num_sets <= FREELIST_MAX_SETS);
    fl->capacity = num_sets;
    fl->num_free = num_sets;
    for (int i = 0; i < num_sets; ++i)
        fl->free[i] = true;
    for (int i = num_sets; i < FREELIST_MAX_SETS; ++i)
        fl->free[i] = false;
}

static inline bool freelist_alloc(SetFreeList* fl, uint16_t* out_set) {
    for (int s = 0; s < fl->capacity; ++s) {
        if (fl->free[s]) {
            fl->free[s] = false;
            fl->num_free--;
            *out_set = (uint16_t)s;
            return true;
        }
    }
    return false;
}

static inline bool freelist_is_free(const SetFreeList* fl, uint16_t set) {
    return set < fl->capacity && fl->free[set];
}

static inline void freelist_free(SetFreeList* fl, uint16_t set) {
    assert(set < (unsigned)fl->capacity);
    assert(!fl->free[set] && "double free");
    fl->free[set] = true;
    fl->num_free++;
}

// Safe free: skip if already free (for MSG_DEALLOC which may arrive late)
static inline void freelist_free_safe(SetFreeList* fl, uint16_t set) {
    assert(set < (unsigned)fl->capacity);
    if (fl->free[set]) return;
    fl->free[set] = true;
    fl->num_free++;
}

static inline bool freelist_empty(const SetFreeList* fl) {
    return fl->num_free == 0;
}

static inline int freelist_count(const SetFreeList* fl) {
    return fl->num_free;
}
