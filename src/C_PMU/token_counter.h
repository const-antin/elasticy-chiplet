#pragma once
#include <stdint.h>
#include <stdbool.h>
#include "types.h"

// MAX_ENTRIES controls the number of token IDs managed.
// If another header defines it (e.g., bounds.h), that value will be used.
#ifndef MAX_ENTRIES
#define MAX_ENTRIES 65536u
#endif

// TokenCounter manages a free list of token IDs and enforces
// single write per cycle semantics (allocate OR deallocate).
typedef struct TokenCounter {
	// Free list: 1 == free, 0 == allocated
	uint8_t free_list[MAX_ENTRIES];

	// When true, this counter has performed a state-changing write
	// (allocate or deallocate) in the current cycle.
	bool write_locked;
} TokenCounter;

// Initialize all entries to free and clear write lock.
void token_counter_init(TokenCounter* tc);

// Begin a new cycle: clears the write lock to allow one write this cycle.
void token_counter_begin_tick(TokenCounter* tc);

// Attempt to allocate a token ID.
// Finds a free entry, marks it allocated, sets write lock, and returns it.
// Returns true on success and writes the allocated ID to out_id.
// Returns false if write already occurred this cycle or no free entries.
bool token_counter_allocate(TokenCounter* tc, uint32_t* out_id);

// Attempt to deallocate a token ID.
// Marks the entry free and sets write lock. Returns true on success.
// Fails if write already occurred this cycle, the id is out of range,
// or the entry is already free.
bool token_counter_deallocate(TokenCounter* tc, uint32_t id);

// Utility: check if a given id is currently free.
bool token_counter_is_free(const TokenCounter* tc, uint32_t id);

// Utility: check if an allocation is possible this cycle without modifying state.
// Returns true if no write has occurred this cycle and there exists at least
// one free entry in the free list; false otherwise.
bool token_counter_can_allocate(const TokenCounter* tc);

