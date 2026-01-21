// policy_rr_firstfree.c
#include "policy_rr_firstfree.h"
#include <stdlib.h>
#include "bounds.h"

// ---------- RR arbitration ----------
static int rr_pick(void *ctx, const bool has[DIRS], int rr) {
  (void)ctx;
  for (int i = 0; i < DIRS; ++i) {
    int d = (rr + i) % DIRS;
    if (has[d]) return d;
  }
  return -1;
}
ArbitrationPolicy make_rr_policy(void) {
  ArbitrationPolicy p = { .pick_dir = rr_pick, .ctx = NULL };
  return p;
}

// ---------- First-free space (per-PMU ctx) ----------
typedef struct {
  bool *free_bits;   // points to PMU's set_free[]
  int   sets;        // number of sets in that PMU
} FirstFreeCtx;

static bool ff_alloc(void *vctx, uint16_t *out_set) {
  FirstFreeCtx *c = (FirstFreeCtx *)vctx;
  if (!c || !c->free_bits || c->sets <= 0) return false;
  for (int s = 0; s < c->sets; ++s) {
    if (c->free_bits[s]) { c->free_bits[s] = false; *out_set = (uint16_t)s; return true; }
  }
  return false;
}
static void ff_free(void *vctx, uint16_t set) {
  FirstFreeCtx *c = (FirstFreeCtx *)vctx;
  if (!c || !c->free_bits || c->sets <= 0) return;
  if (set < (uint16_t)c->sets) {
    c->free_bits[set] = true;
  } else {
    PMU_BOUNDS_FAIL("ff_free: set out of bounds: set=%u sets=%d", (unsigned)set, c->sets);
  }
}
static bool ff_isfree(void *vctx, uint16_t set) {
  FirstFreeCtx *c = (FirstFreeCtx *)vctx;
  if (!c || !c->free_bits || c->sets <= 0) return false;
  if (set >= (uint16_t)c->sets) {
    PMU_BOUNDS_FAIL("ff_isfree: set out of bounds: set=%u sets=%d", (unsigned)set, c->sets);
  }
  return c->free_bits[set];
}

SpacePolicy make_space_first_free(bool *set_free_bitmap, int sets) {
  FirstFreeCtx *ctx = (FirstFreeCtx *)malloc(sizeof(*ctx));
  ctx->free_bits = set_free_bitmap;
  ctx->sets = sets;
  SpacePolicy sp = { .alloc_set = ff_alloc, .free_set = ff_free, .is_set_free = ff_isfree, .ctx = ctx };
  return sp;
}
