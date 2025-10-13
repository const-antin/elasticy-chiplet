// policy_rr_firstfree.h
#pragma once
#include "policy.h"

// Round-robin arbitration (no state needed)
ArbitrationPolicy make_rr_policy(void);

// First-free space over a per-PMU bitmap (ctx owns pointer only)
SpacePolicy make_space_first_free(bool *set_free_bitmap, int sets);
