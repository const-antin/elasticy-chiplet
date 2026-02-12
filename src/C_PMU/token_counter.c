#include "token_counter.h"
#include <string.h>

void token_counter_init(TokenCounter* tc) {
	if (!tc) return;
	memset(tc->free_list, 1, sizeof(tc->free_list));
	tc->write_locked = false;
}

void token_counter_begin_tick(TokenCounter* tc) {
	if (!tc) return;
	tc->write_locked = false;
}

static inline bool in_range(uint32_t id) {
	return id < MAX_ENTRIES;
}

bool token_counter_allocate(TokenCounter* tc, uint32_t* out_id) {
	if (!tc || !out_id) return false;
	if (tc->write_locked) return false; // single write per cycle

	// Find first free entry (linear scan). For larger sizes, a bitmap/stack could be used.
	for (uint32_t i = 0; i < MAX_ENTRIES; ++i) {
		if (tc->free_list[i]) {
			tc->free_list[i] = 0;  // mark allocated
			tc->write_locked = true;
			*out_id = i;
			return true;
		}
	}
	return false; // no free entries
}

bool token_counter_deallocate(TokenCounter* tc, uint32_t id) {
	if (!tc) return false;
	// if (tc->write_locked) return false; // single write per cycle doesn't apply to deallocate
	if (!in_range(id)) return false;
	if (tc->free_list[id]) return false; // already free

	tc->free_list[id] = 1; // mark free
	// tc->write_locked = true;
	return true;
}

bool token_counter_is_free(const TokenCounter* tc, uint32_t id) {
	if (!tc) return false;
	if (!in_range(id)) return false;
	return tc->free_list[id] != 0;
}

bool token_counter_can_allocate(const TokenCounter* tc) {
	if (!tc) return false;
	if (tc->write_locked) return false;
	// Check if any free slot exists
	for (uint32_t i = 0; i < MAX_ENTRIES; ++i) {
		if (tc->free_list[i]) return true;
	}
	return false;
}

#include "token_counter.h"