#ifndef __BS_PRIM_SWAP_H__
#define __BS_PRIM_SWAP_H__

#include "bs_wide_data.h"

// O(1) internal buffer pointer-swap for same-width WideData objects.
// Preserves WideData::nBits, WideData::nWords, and object addresses (so Module::symbols remain valid).
static inline void bs_prim_swap_val(tUWide& a, tUWide& b)
{
  unsigned int* tmp = a.data;
  a.data = b.data;
  b.data = tmp;
}

template<typename T>
static inline void bs_prim_swap_val(T& a, T& b)
{
  T tmp = a;
  a = b;
  b = tmp;
}

#endif /* __BS_PRIM_SWAP_H__ */
