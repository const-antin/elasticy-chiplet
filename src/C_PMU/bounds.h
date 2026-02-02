#pragma once

// Centralized bounds checks for C_PMU.
// Intentionally "fail fast": print a precise error, then abort, to avoid
// silent memory corruption.

#include <stdio.h>
#include <stdlib.h>

#ifndef PMU_BOUNDS_ABORT
#define PMU_BOUNDS_ABORT 1
#endif

#define PMU_BOUNDS_LOG(fmt, ...)                                                      \
  do {                                                                                \
    fprintf(stderr, "[C_PMU][OOB] %s:%d:%s: " fmt "\n", __FILE__, __LINE__, __func__, \
            ##__VA_ARGS__);                                                           \
    fflush(stderr);                                                                   \
  } while (0)

#if PMU_BOUNDS_ABORT
#define PMU_BOUNDS_FAIL(fmt, ...) \
  do {                            \
    PMU_BOUNDS_LOG(fmt, ##__VA_ARGS__); \
    abort();                      \
  } while (0)
#else
#define PMU_BOUNDS_FAIL(fmt, ...) PMU_BOUNDS_LOG(fmt, ##__VA_ARGS__)
#endif

#define PMU_BOUNDS_CHECK(cond, fmt, ...) \
  do {                                   \
    if (!(cond)) {                       \
      PMU_BOUNDS_FAIL(fmt, ##__VA_ARGS__); \
    }                                    \
  } while (0)

#define PMU_BOUNDS_CHECK_I(idx, limit, what)                                        \
  PMU_BOUNDS_CHECK(((idx) >= 0) && ((idx) < (limit)),                               \
                   "%s out of bounds: idx=%d limit=%d", (what), (int)(idx),         \
                   (int)(limit))

#define PMU_BOUNDS_CHECK_U(idx, limit, what)                                        \
  PMU_BOUNDS_CHECK(((idx) < (limit)), "%s out of bounds: idx=%u limit=%u", (what), \
                   (unsigned)(idx), (unsigned)(limit))

