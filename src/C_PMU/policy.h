// policy.h  (updated to carry ctx)
#pragma once
#include "types.h"
#include "fifo.h"

typedef struct {
  int  (*pick_dir)(void *ctx, const bool has[DIRS], int rr);
  void *ctx;
} ArbitrationPolicy;

typedef struct {
  bool (*alloc_set)(void *ctx, uint16_t *out_set);
  void (*free_set)(void *ctx, uint16_t set);
  bool (*is_set_free)(void *ctx, uint16_t set);
  void *ctx;
} SpacePolicy;