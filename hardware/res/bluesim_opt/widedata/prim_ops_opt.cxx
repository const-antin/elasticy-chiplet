// Opt D: Out-of-line -O3 -march=native implementations of hot wop_prim*Wide
// routines previously compiled as static inline at -O0 inside every MOD_*.cxx.

#include "bs_prim_ops.h"

#include <algorithm>
#include <cstring>

namespace {

inline void copy_words_fast(unsigned int* __restrict dst,
                            const unsigned int* __restrict src,
                            unsigned int nw) {
  if (nw <= 8u) {
    switch (nw) {
      case 0: return;
      case 1: dst[0] = src[0]; return;
      case 2: std::memcpy(dst, src, 8); return;
      case 3: std::memcpy(dst, src, 8); dst[2] = src[2]; return;
      case 4: std::memcpy(dst, src, 16); return;
      case 5: std::memcpy(dst, src, 16); dst[4] = src[4]; return;
      case 6: std::memcpy(dst, src, 16); std::memcpy(dst + 4, src + 4, 8); return;
      case 7: std::memcpy(dst, src, 16); std::memcpy(dst + 4, src + 4, 8); dst[6] = src[6]; return;
      case 8: std::memcpy(dst, src, 32); return;
    }
  }
  std::memcpy(dst, src, static_cast<size_t>(nw) * sizeof(unsigned int));
}

inline void sign_or_zero_extend_tail(unsigned int* __restrict dst,
                                     unsigned int dst_words,
                                     unsigned int result_sz,
                                     unsigned int from_bit,
                                     bool fill_ones) {
  if (from_bit >= result_sz || dst_words == 0u) return;
  unsigned int w = from_bit >> 5;
  unsigned int b = from_bit & 31u;
  if (fill_ones) {
    if (b != 0u) {
      dst[w] |= (~0u << b);
      ++w;
    }
    if (w < dst_words) {
      std::memset(dst + w, 0xFF, static_cast<size_t>(dst_words - w) * sizeof(unsigned int));
    }
    unsigned int rem = result_sz & 31u;
    if (rem) dst[dst_words - 1u] &= (1u << rem) - 1u;
  } else {
    if (b != 0u) {
      dst[w] &= (1u << b) - 1u;
      ++w;
    }
    if (w < dst_words) {
      std::memset(dst + w, 0, static_cast<size_t>(dst_words - w) * sizeof(unsigned int));
    }
  }
}

inline void sra_wide_impl(unsigned int result_sz, unsigned int data_sz,
                          const tUWide& data, unsigned int shift, tUWide& result) {
  unsigned int out_words = result.numWords();
  bool neg = data.extract1(data_sz - 1u);
  if (shift < data_sz) {
    unsigned int keep_bits = data_sz - shift;
    if (shift == 0u) {
      unsigned int src_words = data.numWords();
      unsigned int copy_w = (src_words < out_words) ? src_words : out_words;
      copy_words_fast(result.data, data.data, copy_w);
    } else {
      data.wop_extractWide(data_sz - 1u, shift, result);
    }
    sign_or_zero_extend_tail(result.data, out_words, result_sz, keep_bits, neg);
  } else {
    std::memset(result.data, neg ? 0xFF : 0x00, static_cast<size_t>(out_words) * sizeof(unsigned int));
    if (neg) {
      unsigned int rem = result_sz & 31u;
      if (rem && out_words > 0u) result.data[out_words - 1u] &= (1u << rem) - 1u;
    }
  }
}

}  // namespace

void wop_primSignExtWide(unsigned int result_sz, unsigned int data_sz,
                         const tUWide& data, tUWide& result) {
  unsigned int src_words = NUM_WORDS(data_sz);
  unsigned int dst_words = result.numWords();
  unsigned int copy_w = (src_words < dst_words) ? src_words : dst_words;
  copy_words_fast(result.data, data.data, copy_w);
  bool neg = data.extract1(data_sz - 1u);
  sign_or_zero_extend_tail(result.data, dst_words, result_sz, data_sz, neg);
}

void wop_primSignExtWide(unsigned int result_sz, unsigned int data_sz,
                         unsigned long long data, tUWide& result) {
  unsigned int dst_words = result.numWords();
  if (dst_words > 0u) result.data[0] = static_cast<unsigned int>(data);
  if (dst_words > 1u) result.data[1] = static_cast<unsigned int>(data >> 32);
  bool neg = ((data & (1ull << (data_sz - 1u))) != 0ull);
  sign_or_zero_extend_tail(result.data, dst_words, result_sz, data_sz, neg);
}

void wop_primZeroExtWide(unsigned int result_sz, unsigned int data_sz,
                         const tUWide& data, tUWide& result) {
  unsigned int src_words = NUM_WORDS(data_sz);
  unsigned int dst_words = result.numWords();
  unsigned int copy_w = (src_words < dst_words) ? src_words : dst_words;
  copy_words_fast(result.data, data.data, copy_w);
  sign_or_zero_extend_tail(result.data, dst_words, result_sz, data_sz, false);
}

void wop_primZeroExtWide(unsigned int result_sz, unsigned int data_sz,
                         unsigned long long data, tUWide& result) {
  unsigned int dst_words = result.numWords();
  if (dst_words > 0u) result.data[0] = static_cast<unsigned int>(data);
  if (dst_words > 1u) result.data[1] = static_cast<unsigned int>(data >> 32);
  sign_or_zero_extend_tail(result.data, dst_words, result_sz, data_sz, false);
}

void wop_primShiftRAWide(unsigned int result_sz, unsigned int data_sz,
                         const tUWide& data, unsigned int /* shift_sz */,
                         unsigned char shift, tUWide& result) {
  sra_wide_impl(result_sz, data_sz, data, static_cast<unsigned int>(shift), result);
}

void wop_primShiftRAWide(unsigned int result_sz, unsigned int data_sz,
                         const tUWide& data, unsigned int /* shift_sz */,
                         unsigned int shift, tUWide& result) {
  sra_wide_impl(result_sz, data_sz, data, shift, result);
}

void wop_primShiftRAWide(unsigned int result_sz, unsigned int data_sz,
                         const tUWide& data, unsigned int /* shift_sz */,
                         unsigned long long shift, tUWide& result) {
  if (shift < static_cast<unsigned long long>(data_sz)) {
    sra_wide_impl(result_sz, data_sz, data, static_cast<unsigned int>(shift), result);
  } else {
    sra_wide_impl(result_sz, data_sz, data, data_sz, result);
  }
}

void wop_primShiftRAWide(unsigned int result_sz, unsigned int data_sz,
                         const tUWide& data, unsigned int /* shift_sz */,
                         const tUWide& shift, tUWide& result) {
  tUInt32 shift32 = shift.extract32(std::min(32u, shift.size()), 0u);
  if (shift.is_clear(33u) && (shift32 < data_sz)) {
    sra_wide_impl(result_sz, data_sz, data, shift32, result);
  } else {
    sra_wide_impl(result_sz, data_sz, data, data_sz, result);
  }
}

void wop_primExtractWide(unsigned int /* dst_sz */, unsigned int src_sz,
                         tUInt8 src,
                         unsigned int /* high_sz */, unsigned int high,
                         unsigned int /* low_sz */, unsigned int low,
                         tUWide& dst) {
  WideData srcW(src_sz, static_cast<tUInt32>(src));
  srcW.wop_extractWide(high, low, dst);
}

void wop_primExtractWide(unsigned int /* dst_sz */, unsigned int src_sz,
                         tUInt32 src,
                         unsigned int /* high_sz */, unsigned int high,
                         unsigned int /* low_sz */, unsigned int low,
                         tUWide& dst) {
  WideData srcW(src_sz, src);
  srcW.wop_extractWide(high, low, dst);
}

void wop_primExtractWide(unsigned int /* dst_sz */, unsigned int src_sz,
                         tUInt64 src,
                         unsigned int /* high_sz */, unsigned int high,
                         unsigned int /* low_sz */, unsigned int low,
                         tUWide& dst) {
  WideData srcW(src_sz, src);
  srcW.wop_extractWide(high, low, dst);
}

void wop_primExtractWide(unsigned int /* dst_sz */, unsigned int /* src_sz */,
                         const tUWide& src,
                         unsigned int /* high_sz */, unsigned int high,
                         unsigned int /* low_sz */, unsigned int low,
                         tUWide& dst) {
  src.wop_extractWide(high, low, dst);
}
