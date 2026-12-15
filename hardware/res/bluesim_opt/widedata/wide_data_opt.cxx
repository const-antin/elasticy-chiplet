// Drop-in ABI-compatible, -O3 -march=native optimized replacement for
// Bluesim's wide_data.o (Step 2 / Opt A).
//
// Key optimizations over stock BSC wide_data.o:
// 1. Hoists nWords and uses __restrict pointers so Clang generates NEON SIMD
//    loops instead of scalar 32-bit loops that reload this->nWords every word.
// 2. Inline small-word copy (nw <= 16) + memcpy (> 16) avoids _platform_memmove
//    PLT overhead on small widths while hitting full memory bandwidth on wide ones.
// 3. 64-bit carry-chain (unsigned __int128) for wop_add / wop_sub / operator+/-.
// 4. Word-aligned fast paths + branchless NEON unaligned loops for
//    wop_extractWide, extractWide, and build_concat.
// 5. Fast XOR-accumulate / memcmp for operator== / operator!=.
// 6. memset + top-word mask for init=true / write_undet / clear / set.

#include "bs_wide_data.h"
#include "bs_target.h"

#include <algorithm>
#include <cmath>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstring>

// Provided by mem_alloc.o (mem_alloc_opt.cxx)
extern void* alloc_mem(unsigned int nWords);
extern void free_mem(void* ptr, unsigned int nWords);

namespace {

inline unsigned int top_word_mask(unsigned int bits) {
  unsigned int rem = bits & 31u;
  return rem ? ((1u << rem) - 1u) : ~0u;
}

inline void mask_top(unsigned int* data, unsigned int nWords, unsigned int nBits) {
  unsigned int rem = nBits & 31u;
  if (rem && nWords > 0) {
    data[nWords - 1] &= (1u << rem) - 1u;
  }
}

inline void fast_copy_words(unsigned int* __restrict dst,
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
  if (nw <= 16u) {
    std::memcpy(dst, src, 32);
    unsigned int rem = nw - 8u;
    if (rem == 8u) {
      std::memcpy(dst + 8, src + 8, 32);
      return;
    }
    for (unsigned int i = 8u; i < nw; ++i) dst[i] = src[i];
    return;
  }
  std::memcpy(dst, src, static_cast<size_t>(nw) * sizeof(unsigned int));
}

inline bool fast_eq_words(const unsigned int* __restrict a,
                          const unsigned int* __restrict b,
                          unsigned int nw) {
  if (nw <= 8u) {
    unsigned int diff = 0u;
    for (unsigned int i = 0; i < nw; ++i) diff |= (a[i] ^ b[i]);
    return diff == 0u;
  }
  return std::memcmp(a, b, static_cast<size_t>(nw) * sizeof(unsigned int)) == 0;
}

inline void fast_extract_wide(const unsigned int* __restrict src_base,
                              unsigned int src_nWords,
                              unsigned int hi, unsigned int lo,
                              unsigned int* __restrict dst,
                              unsigned int dst_nWords) {
  if (hi < lo || dst_nWords == 0) return;
  unsigned int total_bits = hi - lo + 1u;
  unsigned int word_lo = lo >> 5;
  unsigned int bit_lo = lo & 31u;
  unsigned int out_words = NUM_WORDS(total_bits);
  if (out_words > dst_nWords) out_words = dst_nWords;

  if (word_lo >= src_nWords) {
    std::memset(dst, 0, static_cast<size_t>(out_words) * sizeof(unsigned int));
    return;
  }

  const unsigned int* __restrict src = src_base + word_lo;
  unsigned int src_avail = src_nWords - word_lo;

  if (bit_lo == 0u) {
    unsigned int copy_w = (out_words <= src_avail) ? out_words : src_avail;
    fast_copy_words(dst, src, copy_w);
    if (copy_w < out_words) {
      std::memset(dst + copy_w, 0, static_cast<size_t>(out_words - copy_w) * sizeof(unsigned int));
    }
  } else {
    unsigned int rshift = bit_lo;
    unsigned int lshift = 32u - bit_lo;
    unsigned int vec_words = (out_words < src_avail) ? out_words : (src_avail > 0 ? src_avail - 1u : 0u);
    for (unsigned int i = 0; i < vec_words; ++i) {
      dst[i] = (src[i] >> rshift) | (src[i + 1] << lshift);
    }
    if (vec_words < out_words) {
      dst[vec_words] = (vec_words < src_avail) ? (src[vec_words] >> rshift) : 0u;
      for (unsigned int i = vec_words + 1u; i < out_words; ++i) {
        dst[i] = 0u;
      }
    }
  }
  unsigned int rem = total_bits & 31u;
  if (rem && out_words > 0) {
    dst[out_words - 1] &= (1u << rem) - 1u;
  }
}

inline void fast_write_bits(unsigned int* __restrict dst_base,
                            const unsigned int* __restrict src,
                            unsigned int loc, unsigned int nbits) {
  if (nbits == 0u) return;
  unsigned int word_loc = loc >> 5;
  unsigned int bit_loc = loc & 31u;
  unsigned int* __restrict dst = dst_base + word_loc;

  if (bit_loc == 0u) {
    unsigned int full_words = nbits >> 5;
    if (full_words > 0u) {
      fast_copy_words(dst, src, full_words);
    }
    unsigned int rem = nbits & 31u;
    if (rem) {
      unsigned int mask = (1u << rem) - 1u;
      dst[full_words] = (dst[full_words] & ~mask) | (src[full_words] & mask);
    }
  } else {
    unsigned int lshift = bit_loc;
    unsigned int rshift = 32u - bit_loc;
    unsigned int src_words = NUM_WORDS(nbits);
    unsigned int first_bits = (nbits < rshift) ? nbits : rshift;
    unsigned int first_mask = (first_bits == 32u) ? ~0u : (((1u << first_bits) - 1u) << lshift);
    dst[0] = (dst[0] & ~first_mask) | ((src[0] << lshift) & first_mask);
    if (nbits > rshift) {
      unsigned int rem_bits = nbits - rshift;
      unsigned int full_out = rem_bits >> 5;
      for (unsigned int i = 0; i < full_out; ++i) {
        dst[i + 1] = (src[i] >> rshift) | (src[i + 1] << lshift);
      }
      unsigned int tail = rem_bits & 31u;
      if (tail) {
        unsigned int tail_mask = (1u << tail) - 1u;
        unsigned int val = (src[full_out] >> rshift);
        if (full_out + 1u < src_words) {
          val |= (src[full_out + 1u] << lshift);
        }
        dst[full_out + 1u] = (dst[full_out + 1u] & ~tail_mask) | (val & tail_mask);
      }
    }
  }
}

inline void write_undet_words(unsigned int* dst, unsigned int nWords, unsigned int nBits) {
  if (nWords == 0u) return;
  std::memset(dst, 0xAA, static_cast<size_t>(nWords) * sizeof(unsigned int));
  mask_top(dst, nWords, nBits);
}

inline int compare_words(const unsigned int* a, const unsigned int* b, unsigned int nw) {
  for (unsigned int i = nw; i > 0; --i) {
    unsigned int va = a[i - 1];
    unsigned int vb = b[i - 1];
    if (va != vb) return (va < vb) ? -1 : 1;
  }
  return 0;
}

}  // namespace

// ============================================================================
// WideData constructors, assignment, destructor
// ============================================================================

WideData::WideData() : nBits(0), nWords(0), data(nullptr) {}

WideData::WideData(unsigned int bits, bool init)
    : nBits(bits), nWords(NUM_WORDS(bits)) {
  if (nWords > 0u) {
    data = static_cast<unsigned int*>(alloc_mem(nWords));
    if (init) {
      write_undet_words(data, nWords, nBits);
    }
  } else {
    data = nullptr;
  }
}

WideData::WideData(unsigned int bits, const unsigned int array[])
    : nBits(bits), nWords(NUM_WORDS(bits)) {
  if (nWords > 0u) {
    data = static_cast<unsigned int*>(alloc_mem(nWords));
    fast_copy_words(data, array, nWords);
  } else {
    data = nullptr;
  }
}

WideData::WideData(unsigned int bits, unsigned int value)
    : nBits(bits), nWords(NUM_WORDS(bits)) {
  if (nWords > 0u) {
    data = static_cast<unsigned int*>(alloc_mem(nWords));
    data[0] = value;
    if (nWords > 1u) {
      std::memset(data + 1, 0, static_cast<size_t>(nWords - 1u) * sizeof(unsigned int));
    }
    mask_top(data, nWords, nBits);
  } else {
    data = nullptr;
  }
}

WideData::WideData(unsigned int bits, unsigned long long value)
    : nBits(bits), nWords(NUM_WORDS(bits)) {
  if (nWords > 0u) {
    data = static_cast<unsigned int*>(alloc_mem(nWords));
    data[0] = static_cast<unsigned int>(value);
    if (nWords > 1u) {
      data[1] = static_cast<unsigned int>(value >> 32);
      if (nWords > 2u) {
        std::memset(data + 2, 0, static_cast<size_t>(nWords - 2u) * sizeof(unsigned int));
      }
    }
    mask_top(data, nWords, nBits);
  } else {
    data = nullptr;
  }
}

WideData::WideData(unsigned int bits, const char* str)
    : nBits(bits), nWords(NUM_WORDS(bits)) {
  if (nWords > 0u) {
    data = static_cast<unsigned int*>(alloc_mem(nWords));
    std::memset(data, 0, static_cast<size_t>(nWords) * sizeof(unsigned int));
    if (bits > 0u && str != nullptr) {
      unsigned char* bytes = reinterpret_cast<unsigned char*>(data);
      unsigned int nbytes = (bits + 7u) >> 3;
      for (unsigned int i = nbytes; i > 0u; --i) {
        bytes[i - 1u] = static_cast<unsigned char>(*str++);
      }
    }
  } else {
    data = nullptr;
  }
}

WideData::WideData(const WideData& v)
    : nBits(v.nBits), nWords(v.nWords) {
  unsigned int nw = v.nWords;
  if (nw > 0u) {
    unsigned int* __restrict dst = static_cast<unsigned int*>(alloc_mem(nw));
    fast_copy_words(dst, v.data, nw);
    data = dst;
  } else {
    data = nullptr;
  }
}

WideData& WideData::operator=(const WideData& v) {
  unsigned int nw = nWords;
  if (nw > 0u) {
    unsigned int* __restrict dst = data;
    const unsigned int* __restrict src = v.data;
    if (dst != src) {
      fast_copy_words(dst, src, nw);
    }
  }
  return *this;
}

WideData::~WideData() {
  if (data) {
    free_mem(data, nWords);
  }
  nBits = 0;
  nWords = 0;
  data = nullptr;
}

void WideData::setSize(unsigned int width) {
  if (data) {
    free_mem(data, nWords);
  }
  nBits = width;
  nWords = NUM_WORDS(width);
  if (nWords > 0u) {
    data = static_cast<unsigned int*>(alloc_mem(nWords));
  } else {
    data = nullptr;
  }
}

// ============================================================================
// Byte & bit-slice extraction
// ============================================================================

unsigned char WideData::getByte(unsigned int byte_num) const {
  unsigned int word_idx = byte_num >> 2;
  unsigned int shift = (byte_num & 3u) << 3;
  return static_cast<unsigned char>((data[word_idx] >> shift) & 0xFFu);
}

void WideData::setByte(unsigned int byte_num, unsigned char val) {
  unsigned int word_idx = byte_num >> 2;
  unsigned int shift = (byte_num & 3u) << 3;
  unsigned int mask = 0xFFu << shift;
  data[word_idx] = (data[word_idx] & ~mask) | (static_cast<unsigned int>(val) << shift);
}

bool WideData::extract1(unsigned int idx) const {
  return ((data[idx >> 5] >> (idx & 31u)) & 1u) != 0u;
}

unsigned char WideData::extract8(unsigned int hi, unsigned int lo) const {
  return static_cast<unsigned char>(extract32(hi, lo));
}

unsigned int WideData::extract32(unsigned int hi, unsigned int lo) const {
  unsigned int nbits = hi - lo + 1u;
  unsigned int word_lo = lo >> 5;
  unsigned int bit_lo = lo & 31u;
  unsigned int val = data[word_lo] >> bit_lo;
  if (bit_lo + nbits > 32u && word_lo + 1u < nWords) {
    val |= data[word_lo + 1u] << (32u - bit_lo);
  }
  if (nbits < 32u) {
    val &= (1u << nbits) - 1u;
  }
  return val;
}

unsigned long long WideData::extract64(unsigned int hi, unsigned int lo) const {
  unsigned int nbits = hi - lo + 1u;
  unsigned int word_lo = lo >> 5;
  unsigned int bit_lo = lo & 31u;
  unsigned long long lo64 = data[word_lo];
  if (word_lo + 1u < nWords) {
    lo64 |= static_cast<unsigned long long>(data[word_lo + 1u]) << 32;
  }
  unsigned long long val = lo64 >> bit_lo;
  if (bit_lo != 0u && (bit_lo + nbits) > 64u && (word_lo + 2u) < nWords) {
    val |= static_cast<unsigned long long>(data[word_lo + 2u]) << (64u - bit_lo);
  }
  if (nbits < 64u) {
    val &= (1ull << nbits) - 1ull;
  }
  return val;
}

WideData WideData::extractWide(unsigned int hi, unsigned int lo) const {
  unsigned int nbits = hi - lo + 1u;
  WideData res(nbits, false);
  fast_extract_wide(data, nWords, hi, lo, res.data, res.nWords);
  return res;
}

void WideData::wop_extractWide(unsigned int hi, unsigned int lo, WideData& result) const {
  fast_extract_wide(data, nWords, hi, lo, result.data, result.nWords);
}

// ============================================================================
// Clear / Set / Copy / Write / is_clear
// ============================================================================

void WideData::clear(unsigned int from) {
  if (from >= nBits || nWords == 0u) return;
  unsigned int w = from >> 5;
  unsigned int b = from & 31u;
  if (b != 0u) {
    data[w] &= (1u << b) - 1u;
    ++w;
  }
  if (w < nWords) {
    std::memset(data + w, 0, static_cast<size_t>(nWords - w) * sizeof(unsigned int));
  }
}

void WideData::clear(unsigned int from, unsigned int to) {
  if (from > to || from >= nBits || nWords == 0u) return;
  if (to >= nBits) to = nBits - 1u;
  unsigned int w_from = from >> 5;
  unsigned int b_from = from & 31u;
  unsigned int w_to = to >> 5;
  unsigned int b_to = to & 31u;
  if (w_from == w_to) {
    unsigned int n = b_to - b_from + 1u;
    unsigned int mask = (n == 32u) ? ~0u : (((1u << n) - 1u) << b_from);
    data[w_from] &= ~mask;
  } else {
    if (b_from != 0u) {
      data[w_from] &= (1u << b_from) - 1u;
      ++w_from;
    }
    if (w_from < w_to) {
      std::memset(data + w_from, 0, static_cast<size_t>(w_to - w_from) * sizeof(unsigned int));
    }
    unsigned int hi_mask = (b_to == 31u) ? ~0u : ((1u << (b_to + 1u)) - 1u);
    data[w_to] &= ~hi_mask;
  }
}

void WideData::set(unsigned int from) {
  if (from >= nBits || nWords == 0u) return;
  unsigned int w = from >> 5;
  unsigned int b = from & 31u;
  if (b != 0u) {
    data[w] |= (~0u << b);
    ++w;
  }
  if (w < nWords) {
    std::memset(data + w, 0xFF, static_cast<size_t>(nWords - w) * sizeof(unsigned int));
  }
  mask_top(data, nWords, nBits);
}

void WideData::set(unsigned int from, unsigned int to) {
  if (from > to || from >= nBits || nWords == 0u) return;
  if (to >= nBits) to = nBits - 1u;
  unsigned int w_from = from >> 5;
  unsigned int b_from = from & 31u;
  unsigned int w_to = to >> 5;
  unsigned int b_to = to & 31u;
  if (w_from == w_to) {
    unsigned int n = b_to - b_from + 1u;
    unsigned int mask = (n == 32u) ? ~0u : (((1u << n) - 1u) << b_from);
    data[w_from] |= mask;
  } else {
    if (b_from != 0u) {
      data[w_from] |= (~0u << b_from);
      ++w_from;
    }
    if (w_from < w_to) {
      std::memset(data + w_from, 0xFF, static_cast<size_t>(w_to - w_from) * sizeof(unsigned int));
    }
    unsigned int hi_mask = (b_to == 31u) ? ~0u : ((1u << (b_to + 1u)) - 1u);
    data[w_to] |= hi_mask;
  }
}

void WideData::copy(const WideData& src) {
  unsigned int bits = (src.nBits < nBits) ? src.nBits : nBits;
  fast_write_bits(data, src.data, 0u, bits);
}

void WideData::copy(const WideData& src, unsigned int to) {
  if (to >= nBits) return;
  unsigned int avail = nBits - to;
  unsigned int bits = (src.nBits < avail) ? src.nBits : avail;
  fast_write_bits(data, src.data, to, bits);
}

void WideData::write(unsigned int* buf, unsigned int size, unsigned int to) {
  if (to >= nBits || size == 0u) return;
  unsigned int avail = nBits - to;
  unsigned int bits = (size < avail) ? size : avail;
  fast_write_bits(data, buf, to, bits);
}

bool WideData::is_clear(unsigned int from) const {
  if (from >= nBits || nWords == 0u) return true;
  unsigned int w = from >> 5;
  unsigned int b = from & 31u;
  if (b != 0u) {
    if ((data[w] & (~0u << b)) != 0u) return false;
    ++w;
  }
  for (unsigned int i = w; i < nWords; ++i) {
    if (data[i] != 0u) return false;
  }
  return true;
}

bool WideData::is_clear(unsigned int from, unsigned int to) const {
  if (from > to || from >= nBits || nWords == 0u) return true;
  if (to >= nBits) to = nBits - 1u;
  unsigned int w_from = from >> 5;
  unsigned int b_from = from & 31u;
  unsigned int w_to = to >> 5;
  unsigned int b_to = to & 31u;
  if (w_from == w_to) {
    unsigned int n = b_to - b_from + 1u;
    unsigned int mask = (n == 32u) ? ~0u : (((1u << n) - 1u) << b_from);
    return (data[w_from] & mask) == 0u;
  }
  if (b_from != 0u) {
    if ((data[w_from] & (~0u << b_from)) != 0u) return false;
    ++w_from;
  }
  for (unsigned int i = w_from; i < w_to; ++i) {
    if (data[i] != 0u) return false;
  }
  unsigned int hi_mask = (b_to == 31u) ? ~0u : ((1u << (b_to + 1u)) - 1u);
  return (data[w_to] & hi_mask) == 0u;
}

// ============================================================================
// build_concat (all 6 overloads)
// ============================================================================

WideData& WideData::build_concat(bool src, unsigned int loc, unsigned int nbits) {
  unsigned int v = src ? 1u : 0u;
  fast_write_bits(data, &v, loc, nbits);
  return *this;
}

WideData& WideData::build_concat(unsigned char src, unsigned int loc, unsigned int nbits) {
  unsigned int v = static_cast<unsigned int>(src);
  fast_write_bits(data, &v, loc, nbits);
  return *this;
}

WideData& WideData::build_concat(int src, unsigned int loc, unsigned int nbits) {
  unsigned int v = static_cast<unsigned int>(src);
  fast_write_bits(data, &v, loc, nbits);
  return *this;
}

WideData& WideData::build_concat(unsigned int src, unsigned int loc, unsigned int nbits) {
  fast_write_bits(data, &src, loc, nbits);
  return *this;
}

WideData& WideData::build_concat(unsigned long long src, unsigned int loc, unsigned int nbits) {
  unsigned int buf[2];
  buf[0] = static_cast<unsigned int>(src);
  buf[1] = static_cast<unsigned int>(src >> 32);
  fast_write_bits(data, buf, loc, nbits);
  return *this;
}

WideData& WideData::build_concat(const WideData& src, unsigned int loc, unsigned int nbits) {
  fast_write_bits(data, src.data, loc, nbits);
  return *this;
}

// ============================================================================
// Formatting / printing methods
// ============================================================================

void WideData::print_binary(Target* dest, unsigned int field_width) const {
  unsigned int ndigits = nBits;
  if (field_width == 0u) {
    while (ndigits > 1u && !extract1(ndigits - 1u)) --ndigits;
    if (ndigits == 0u) { dest->write_char('0'); return; }
  } else if (field_width > ndigits) {
    dest->write_char('0', field_width - ndigits);
  }
  for (unsigned int i = ndigits; i > 0u; --i) {
    dest->write_char(extract1(i - 1u) ? '1' : '0');
  }
}

void WideData::print_hex(Target* dest, unsigned int field_width) const {
  unsigned int ndigits = (nBits + 3u) >> 2;
  static const char hex_chars[] = "0123456789abcdef";
  if (field_width == 0u) {
    while (ndigits > 1u) {
      unsigned int lo = (ndigits - 1u) * 4u;
      unsigned int hi = lo + 3u;
      if (hi >= nBits) hi = nBits - 1u;
      if (extract32(hi, lo) != 0u) break;
      --ndigits;
    }
    if (ndigits == 0u) { dest->write_char('0'); return; }
  } else if (field_width > ndigits) {
    dest->write_char('0', field_width - ndigits);
  }
  for (unsigned int i = ndigits; i > 0u; --i) {
    unsigned int lo = (i - 1u) * 4u;
    unsigned int hi = lo + 3u;
    if (hi >= nBits) hi = nBits - 1u;
    unsigned int nibble = extract32(hi, lo);
    dest->write_char(hex_chars[nibble & 0xFu]);
  }
}

void WideData::print_octal(Target* dest, unsigned int field_width) const {
  unsigned int ndigits = (nBits + 2u) / 3u;
  if (field_width == 0u) {
    while (ndigits > 1u) {
      unsigned int lo = (ndigits - 1u) * 3u;
      unsigned int hi = lo + 2u;
      if (hi >= nBits) hi = nBits - 1u;
      if (extract32(hi, lo) != 0u) break;
      --ndigits;
    }
    if (ndigits == 0u) { dest->write_char('0'); return; }
  } else if (field_width > ndigits) {
    dest->write_char('0', field_width - ndigits);
  }
  for (unsigned int i = ndigits; i > 0u; --i) {
    unsigned int lo = (i - 1u) * 3u;
    unsigned int hi = lo + 2u;
    if (hi >= nBits) hi = nBits - 1u;
    unsigned int oct = extract32(hi, lo);
    dest->write_char(static_cast<char>('0' + (oct & 7u)));
  }
}

unsigned int WideData::max_decimal_digits(unsigned int bits, bool is_signed) {
  if (bits == 0u) return 1u;
  double digits = std::ceil(static_cast<double>(is_signed ? (bits - 1u) : bits) * 0.3010299956639812);
  unsigned int d = (digits < 1.0) ? 1u : static_cast<unsigned int>(digits);
  return is_signed ? (d + 1u) : d;
}

void WideData::print_decimal(Target* dest, unsigned int field_width, bool is_signed) const {
  if (nBits == 0u) {
    if (field_width > 1u) dest->write_char(' ', field_width - 1u);
    dest->write_char('0');
    return;
  }
  bool neg = is_signed && extract1(nBits - 1u);
  WideData tmp(*this);
  if (neg) {
    wop_neg(*this, tmp);
  }
  unsigned int max_d = max_decimal_digits(nBits, false) + 2u;
  char* buf = new char[max_d];
  unsigned int pos = 0u;
  // Repeatedly divide tmp by 10^9 or 10
  while (!is_zero(tmp)) {
    unsigned long long rem = 0;
    for (unsigned int i = tmp.nWords; i > 0u; --i) {
      unsigned long long cur = (rem << 32) | tmp.data[i - 1u];
      tmp.data[i - 1u] = static_cast<unsigned int>(cur / 10ull);
      rem = cur % 10ull;
    }
    buf[pos++] = static_cast<char>('0' + rem);
  }
  if (pos == 0u) {
    buf[pos++] = '0';
  }
  unsigned int total_len = pos + (neg ? 1u : 0u);
  if (field_width > total_len) {
    dest->write_char(' ', field_width - total_len);
  }
  if (neg) {
    dest->write_char('-');
  }
  for (unsigned int i = pos; i > 0u; --i) {
    dest->write_char(buf[i - 1u]);
  }
  delete[] buf;
}

// ============================================================================
// Division helper (Knuth / bit-by-bit restore, exported symbol wide_quot_rem)
// ============================================================================

void wide_quot_rem(const WideData& num, const WideData& den,
                   unsigned int* quot, unsigned int* rem) {
  unsigned int nw = num.numWords();
  unsigned int nb = num.size();
  if (is_zero(den)) {
    std::raise(SIGFPE);
    return;
  }
  if (quot) std::memset(quot, 0, static_cast<size_t>(nw) * sizeof(unsigned int));
  unsigned int* r = rem ? rem : static_cast<unsigned int*>(alloc_mem(nw));
  std::memset(r, 0, static_cast<size_t>(nw) * sizeof(unsigned int));

  const unsigned int* d = den.data;
  const unsigned int* n = num.data;
  for (unsigned int bit = nb; bit > 0u; --bit) {
    unsigned int bidx = bit - 1u;
    // r = (r << 1) | bit(num, bidx)
    unsigned int carry = (n[bidx >> 5] >> (bidx & 31u)) & 1u;
    for (unsigned int i = 0; i < nw; ++i) {
      unsigned int next_carry = r[i] >> 31;
      r[i] = (r[i] << 1) | carry;
      carry = next_carry;
    }
    if (compare_words(r, d, nw) >= 0) {
      unsigned long long borrow = 0;
      for (unsigned int i = 0; i < nw; ++i) {
        unsigned long long diff = static_cast<unsigned long long>(r[i]) -
                                  static_cast<unsigned long long>(d[i]) - borrow;
        r[i] = static_cast<unsigned int>(diff);
        borrow = (diff >> 63) & 1ull;
      }
      if (quot) {
        quot[bidx >> 5] |= (1u << (bidx & 31u));
      }
    }
  }
  if (!rem) free_mem(r, nw);
}

// ============================================================================
// wop_* in-place wide operations (Opt A hot paths)
// ============================================================================

WideData bs_wide_tmp(unsigned int width) {
  return WideData(width, false);
}

void wop_and(const WideData& a, const WideData& b, WideData& c) {
  const unsigned int nw = a.numWords();
  const unsigned int* __restrict pa = a.data;
  const unsigned int* __restrict pb = b.data;
  unsigned int* __restrict pc = c.data;
  for (unsigned int i = 0; i < nw; ++i) {
    pc[i] = pa[i] & pb[i];
  }
}

void wop_or(const WideData& a, const WideData& b, WideData& c) {
  const unsigned int nw = a.numWords();
  const unsigned int* __restrict pa = a.data;
  const unsigned int* __restrict pb = b.data;
  unsigned int* __restrict pc = c.data;
  for (unsigned int i = 0; i < nw; ++i) {
    pc[i] = pa[i] | pb[i];
  }
}

void wop_xor(const WideData& a, const WideData& b, WideData& c) {
  const unsigned int nw = a.numWords();
  const unsigned int* __restrict pa = a.data;
  const unsigned int* __restrict pb = b.data;
  unsigned int* __restrict pc = c.data;
  for (unsigned int i = 0; i < nw; ++i) {
    pc[i] = pa[i] ^ pb[i];
  }
}

void wop_inv(const WideData& a, WideData& c) {
  const unsigned int nw = a.numWords();
  const unsigned int* __restrict pa = a.data;
  unsigned int* __restrict pc = c.data;
  for (unsigned int i = 0; i < nw; ++i) {
    pc[i] = ~pa[i];
  }
  mask_top(pc, nw, c.size());
}

void wop_neg(const WideData& v, WideData& result) {
  const unsigned int nw = v.numWords();
  const unsigned int* __restrict pv = v.data;
  unsigned int* __restrict pr = result.data;
  uint64_t carry = 1u;
  unsigned int i = 0u;
  for (; i + 1u < nw; i += 2u) {
    uint64_t val;
    std::memcpy(&val, pv + i, sizeof(uint64_t));
    unsigned __int128 sum = static_cast<unsigned __int128>(~val) + carry;
    uint64_t lo = static_cast<uint64_t>(sum);
    carry = static_cast<uint64_t>(sum >> 64);
    std::memcpy(pr + i, &lo, sizeof(uint64_t));
  }
  if (i < nw) {
    uint64_t sum = static_cast<uint64_t>(~pv[i]) + carry;
    pr[i] = static_cast<unsigned int>(sum);
  }
  mask_top(pr, nw, result.size());
}

void wop_srl(const WideData& a, unsigned int x, WideData& c) {
  const unsigned int nw = c.numWords();
  const unsigned int nb = a.size();
  if (x == 0u) {
    if (c.data != a.data) fast_copy_words(c.data, a.data, nw);
    return;
  }
  if (x >= nb) {
    std::memset(c.data, 0, static_cast<size_t>(nw) * sizeof(unsigned int));
    return;
  }
  unsigned int keep_bits = nb - x;
  fast_extract_wide(a.data, a.numWords(), nb - 1u, x, c.data, nw);
  c.clear(keep_bits);
}

void wop_sl(const WideData& a, unsigned int x, WideData& c) {
  const unsigned int nw = c.numWords();
  const unsigned int nb = a.size();
  if (x == 0u) {
    if (c.data != a.data) fast_copy_words(c.data, a.data, nw);
    return;
  }
  if (x >= nb) {
    std::memset(c.data, 0, static_cast<size_t>(nw) * sizeof(unsigned int));
    return;
  }
  unsigned int word_shift = x >> 5;
  unsigned int bit_shift = x & 31u;
  unsigned int* __restrict dst = c.data;
  const unsigned int* __restrict src = a.data;
  if (bit_shift == 0u) {
    // Copy backwards in case of aliasing, or fast_copy when distinct
    if (dst != src) {
      fast_copy_words(dst + word_shift, src, nw - word_shift);
    } else {
      std::memmove(dst + word_shift, src, static_cast<size_t>(nw - word_shift) * sizeof(unsigned int));
    }
    if (word_shift > 0u) {
      std::memset(dst, 0, static_cast<size_t>(word_shift) * sizeof(unsigned int));
    }
  } else {
    unsigned int lshift = bit_shift;
    unsigned int rshift = 32u - bit_shift;
    for (unsigned int i = nw; i > word_shift + 1u; --i) {
      unsigned int dst_i = i - 1u;
      unsigned int src_i = dst_i - word_shift;
      dst[dst_i] = (src[src_i] << lshift) | (src[src_i - 1u] >> rshift);
    }
    dst[word_shift] = src[0] << lshift;
    if (word_shift > 0u) {
      std::memset(dst, 0, static_cast<size_t>(word_shift) * sizeof(unsigned int));
    }
  }
  mask_top(dst, nw, c.size());
}

void wop_add(const WideData& a, const WideData& b, WideData& c) {
  const unsigned int nw = a.numWords();
  const unsigned int* __restrict pa = a.data;
  const unsigned int* __restrict pb = b.data;
  unsigned int* __restrict pc = c.data;
  unsigned int i = 0u;
  uint64_t carry = 0u;
  for (; i + 1u < nw; i += 2u) {
    uint64_t va, vb;
    std::memcpy(&va, pa + i, sizeof(uint64_t));
    std::memcpy(&vb, pb + i, sizeof(uint64_t));
    unsigned __int128 sum = static_cast<unsigned __int128>(va) + static_cast<unsigned __int128>(vb) + carry;
    uint64_t lo = static_cast<uint64_t>(sum);
    carry = static_cast<uint64_t>(sum >> 64);
    std::memcpy(pc + i, &lo, sizeof(uint64_t));
  }
  if (i < nw) {
    uint64_t sum = static_cast<uint64_t>(pa[i]) + static_cast<uint64_t>(pb[i]) + carry;
    pc[i] = static_cast<unsigned int>(sum);
  }
  mask_top(pc, nw, c.size());
}

void wop_sub(const WideData& a, const WideData& b, WideData& c) {
  const unsigned int nw = a.numWords();
  const unsigned int* __restrict pa = a.data;
  const unsigned int* __restrict pb = b.data;
  unsigned int* __restrict pc = c.data;
  unsigned int i = 0u;
  uint64_t borrow = 0u;
  for (; i + 1u < nw; i += 2u) {
    uint64_t va, vb;
    std::memcpy(&va, pa + i, sizeof(uint64_t));
    std::memcpy(&vb, pb + i, sizeof(uint64_t));
    unsigned __int128 diff = static_cast<unsigned __int128>(va) - static_cast<unsigned __int128>(vb) - borrow;
    uint64_t lo = static_cast<uint64_t>(diff);
    borrow = static_cast<uint64_t>((diff >> 127) & 1u);
    std::memcpy(pc + i, &lo, sizeof(uint64_t));
  }
  if (i < nw) {
    uint64_t diff = static_cast<uint64_t>(pa[i]) - static_cast<uint64_t>(pb[i]) - borrow;
    pc[i] = static_cast<unsigned int>(diff);
  }
  mask_top(pc, nw, c.size());
}

void wop_mul(const WideData& a, const WideData& b, WideData& c) {
  const unsigned int nwa = a.numWords();
  const unsigned int nwb = b.numWords();
  const unsigned int nwc = c.numWords();
  unsigned int* __restrict pc = c.data;
  const unsigned int* __restrict pa = a.data;
  const unsigned int* __restrict pb = b.data;
  std::memset(pc, 0, static_cast<size_t>(nwc) * sizeof(unsigned int));
  for (unsigned int i = 0; i < nwa && i < nwc; ++i) {
    uint64_t va = pa[i];
    if (va == 0u) continue;
    uint64_t carry = 0u;
    unsigned int jmax = (nwc - i < nwb) ? (nwc - i) : nwb;
    for (unsigned int j = 0; j < jmax; ++j) {
      uint64_t prod = va * static_cast<uint64_t>(pb[j]) + static_cast<uint64_t>(pc[i + j]) + carry;
      pc[i + j] = static_cast<unsigned int>(prod);
      carry = prod >> 32;
    }
    unsigned int k = i + jmax;
    while (carry != 0u && k < nwc) {
      uint64_t sum = static_cast<uint64_t>(pc[k]) + carry;
      pc[k] = static_cast<unsigned int>(sum);
      carry = sum >> 32;
      ++k;
    }
  }
  mask_top(pc, nwc, c.size());
}

void wop_quot(const WideData& a, const WideData& b, WideData& c) {
  wide_quot_rem(a, b, c.data, nullptr);
  mask_top(c.data, c.numWords(), c.size());
}

void wop_rem(const WideData& a, const WideData& b, WideData& c) {
  wide_quot_rem(a, b, nullptr, c.data);
  mask_top(c.data, c.numWords(), c.size());
}

// Export BOTH const and non-const overloads for 100% symbol compatibility
// (bs_wide_data.h declares const WideData&, stock wide_data.o exports non-const WideData&).
void wop_maskWide(unsigned int n, const WideData& val, WideData& result) {
  if (n > 0u) {
    val.wop_extractWide(n - 1u, 0u, result);
  }
}

void wop_maskWide(unsigned int n, WideData& val, WideData& result) {
  if (n > 0u) {
    val.wop_extractWide(n - 1u, 0u, result);
  }
}

// ============================================================================
// Friend operators returning WideData / bool
// ============================================================================

WideData operator&(const WideData& v1, const WideData& v2) {
  WideData res(v1.nBits, false);
  wop_and(v1, v2, res);
  return res;
}

WideData operator|(const WideData& v1, const WideData& v2) {
  WideData res(v1.nBits, false);
  wop_or(v1, v2, res);
  return res;
}

WideData operator^(const WideData& v1, const WideData& v2) {
  WideData res(v1.nBits, false);
  wop_xor(v1, v2, res);
  return res;
}

WideData operator~(const WideData& v) {
  WideData res(v.nBits, false);
  wop_inv(v, res);
  return res;
}

WideData operator>>(const WideData& value, unsigned int shift) {
  WideData res(value.nBits, false);
  wop_srl(value, shift, res);
  return res;
}

WideData operator<<(const WideData& value, unsigned int shift) {
  WideData res(value.nBits, false);
  wop_sl(value, shift, res);
  return res;
}

WideData operator-(const WideData& v) {
  WideData res(v.nBits, false);
  wop_neg(v, res);
  return res;
}

WideData operator+(const WideData& v1, const WideData& v2) {
  WideData res(v1.nBits, false);
  wop_add(v1, v2, res);
  return res;
}

WideData operator-(const WideData& v1, const WideData& v2) {
  WideData res(v1.nBits, false);
  wop_sub(v1, v2, res);
  return res;
}

WideData operator*(const WideData& v1, const WideData& v2) {
  WideData res(v1.nBits + v2.nBits, false);
  wop_mul(v1, v2, res);
  return res;
}

WideData operator/(const WideData& v1, const WideData& v2) {
  WideData res(v1.nBits, false);
  wop_quot(v1, v2, res);
  return res;
}

WideData operator%(const WideData& v1, const WideData& v2) {
  WideData res(v1.nBits, false);
  wop_rem(v1, v2, res);
  return res;
}

bool operator==(const WideData& v1, const WideData& v2) {
  return fast_eq_words(v1.data, v2.data, v1.nWords);
}

bool operator!=(const WideData& v1, const WideData& v2) {
  return !fast_eq_words(v1.data, v2.data, v1.nWords);
}

bool operator<(const WideData& v1, const WideData& v2) {
  return compare_words(v1.data, v2.data, v1.nWords) < 0;
}

bool operator>(const WideData& v1, const WideData& v2) {
  return compare_words(v1.data, v2.data, v1.nWords) > 0;
}

bool operator<=(const WideData& v1, const WideData& v2) {
  return compare_words(v1.data, v2.data, v1.nWords) <= 0;
}

bool operator>=(const WideData& v1, const WideData& v2) {
  return compare_words(v1.data, v2.data, v1.nWords) >= 0;
}

// ============================================================================
// Free utility functions declared in bs_wide_data.h
// ============================================================================

void init_val(WideData& v, unsigned int width) {
  v.setSize(width);
}

void init_val(unsigned long long /* unused */, unsigned int /* unused */) {}

void dump_val(unsigned long long v, unsigned int width) {
  unsigned int digits = (width + 3u) >> 2;
  std::printf("0x%0*llx", static_cast<int>(digits), v);
}

void dump_val(const WideData& v, unsigned int /* unused */) {
  FileTarget target(stdout);
  target.write_string("0x");
  v.print_hex(&target, 0u);
}

void write_undet(bool* pValue, unsigned int /* width */) {
  *pValue = false;
}

void write_undet(unsigned char* pValue, unsigned int width) {
  unsigned char mask = (width >= 8u) ? 0xFFu : static_cast<unsigned char>((1u << width) - 1u);
  *pValue = static_cast<unsigned char>(0xAAu & mask);
}

void write_undet(unsigned int* pValue, unsigned int width) {
  unsigned int mask = (width >= 32u) ? ~0u : ((1u << width) - 1u);
  *pValue = 0xAAAAAAAAu & mask;
}

void write_undet(unsigned long long* pValue, unsigned int width) {
  unsigned long long mask = (width >= 64u) ? ~0ull : ((1ull << width) - 1ull);
  *pValue = 0xAAAAAAAAAAAAAAAAull & mask;
}

void write_undet(WideData* pValue, unsigned int /* width */) {
  write_undet_words(pValue->data, pValue->nWords, pValue->nBits);
}

void mask_high_bits(bool* pValue, unsigned int width) {
  if (width == 0u) *pValue = false;
}

void mask_high_bits(unsigned char* pValue, unsigned int width) {
  if (width < 8u) *pValue &= static_cast<unsigned char>((1u << width) - 1u);
}

void mask_high_bits(unsigned int* pValue, unsigned int width) {
  if (width < 32u) *pValue &= (1u << width) - 1u;
}

void mask_high_bits(unsigned long long* pValue, unsigned int width) {
  if (width < 64u) *pValue &= (1ull << width) - 1ull;
}

void mask_high_bits(WideData* pValue, unsigned int /* width */) {
  mask_top(pValue->data, pValue->numWords(), pValue->size());
}

bool is_zero(unsigned char v) { return v == 0u; }
bool is_zero(unsigned int v) { return v == 0u; }
bool is_zero(unsigned long long v) { return v == 0ull; }
bool is_zero(const WideData& v) {
  const unsigned int nw = v.numWords();
  const unsigned int* __restrict p = v.data;
  for (unsigned int i = 0; i < nw; ++i) {
    if (p[i] != 0u) return false;
  }
  return true;
}

bool is_bit_set(unsigned char v, unsigned int n) { return ((v >> n) & 1u) != 0u; }
bool is_bit_set(unsigned int v, unsigned int n) { return ((v >> n) & 1u) != 0u; }
bool is_bit_set(unsigned long long v, unsigned int n) { return ((v >> n) & 1ull) != 0ull; }
bool is_bit_set(const WideData& v, unsigned int n) { return v.extract1(n); }

bool chunks_eq(unsigned char x, unsigned char y, unsigned int n, unsigned int width) {
  unsigned int shift = n * width;
  unsigned int mask = (width >= 8u) ? 0xFFu : ((1u << width) - 1u);
  return (((x ^ y) >> shift) & mask) == 0u;
}

bool chunks_eq(unsigned int x, unsigned int y, unsigned int n, unsigned int width) {
  unsigned int shift = n * width;
  unsigned int mask = (width >= 32u) ? ~0u : ((1u << width) - 1u);
  return (((x ^ y) >> shift) & mask) == 0u;
}

bool chunks_eq(unsigned long long x, unsigned long long y, unsigned int n, unsigned int width) {
  unsigned int shift = n * width;
  unsigned long long mask = (width >= 64u) ? ~0ull : ((1ull << width) - 1ull);
  return (((x ^ y) >> shift) & mask) == 0ull;
}

bool chunks_eq(const WideData& x, const WideData& y, unsigned int n, unsigned int width) {
  if (width == 1u) {
    return x.extract1(n) == y.extract1(n);
  }
  unsigned int lo = n * width;
  unsigned int hi = lo + width - 1u;
  if (width <= 32u) {
    return x.extract32(hi, lo) == y.extract32(hi, lo);
  }
  if (width <= 64u) {
    return x.extract64(hi, lo) == y.extract64(hi, lo);
  }
  // Multi-word range comparison without heap allocation
  unsigned int w_lo = lo >> 5;
  unsigned int b_lo = lo & 31u;
  unsigned int w_hi = hi >> 5;
  unsigned int b_hi = hi & 31u;
  if (w_lo == w_hi) {
    unsigned int bits = b_hi - b_lo + 1u;
    unsigned int mask = (bits == 32u) ? ~0u : (((1u << bits) - 1u) << b_lo);
    return ((x.data[w_lo] ^ y.data[w_lo]) & mask) == 0u;
  }
  if (b_lo != 0u) {
    unsigned int mask = ~0u << b_lo;
    if (((x.data[w_lo] ^ y.data[w_lo]) & mask) != 0u) return false;
    ++w_lo;
  }
  if (w_lo < w_hi) {
    if (!fast_eq_words(x.data + w_lo, y.data + w_lo, w_hi - w_lo)) return false;
  }
  unsigned int hi_mask = (b_hi == 31u) ? ~0u : ((1u << (b_hi + 1u)) - 1u);
  return ((x.data[w_hi] ^ y.data[w_hi]) & hi_mask) == 0u;
}

void xfer_chunk(unsigned char* pDest, unsigned char src, unsigned int n, unsigned int width) {
  unsigned int shift = n * width;
  unsigned char mask = static_cast<unsigned char>(((width >= 8u) ? 0xFFu : ((1u << width) - 1u)) << shift);
  *pDest = static_cast<unsigned char>((*pDest & ~mask) | (src & mask));
}

void xfer_chunk(unsigned int* pDest, unsigned int src, unsigned int n, unsigned int width) {
  unsigned int shift = n * width;
  unsigned int mask = ((width >= 32u) ? ~0u : ((1u << width) - 1u)) << shift;
  *pDest = (*pDest & ~mask) | (src & mask);
}

void xfer_chunk(unsigned long long* pDest, unsigned long long src, unsigned int n, unsigned int width) {
  unsigned int shift = n * width;
  unsigned long long mask = ((width >= 64u) ? ~0ull : ((1ull << width) - 1ull)) << shift;
  *pDest = (*pDest & ~mask) | (src & mask);
}

void xfer_chunk(const WideData* pDest, const WideData& src, unsigned int n, unsigned int width) {
  if (width == 0u) return;
  unsigned int lo = n * width;
  unsigned int hi = lo + width - 1u;
  unsigned int w_lo = lo >> 5;
  unsigned int b_lo = lo & 31u;
  unsigned int w_hi = hi >> 5;
  unsigned int b_hi = hi & 31u;
  unsigned int* dst = pDest->data;
  const unsigned int* s = src.data;
  if (w_lo == w_hi) {
    unsigned int bits = b_hi - b_lo + 1u;
    unsigned int mask = (bits == 32u) ? ~0u : (((1u << bits) - 1u) << b_lo);
    dst[w_lo] = (dst[w_lo] & ~mask) | (s[w_lo] & mask);
  } else {
    if (b_lo != 0u) {
      unsigned int mask = ~0u << b_lo;
      dst[w_lo] = (dst[w_lo] & ~mask) | (s[w_lo] & mask);
      ++w_lo;
    }
    if (w_lo < w_hi) {
      fast_copy_words(dst + w_lo, s + w_lo, w_hi - w_lo);
    }
    unsigned int hi_mask = (b_hi == 31u) ? ~0u : ((1u << (b_hi + 1u)) - 1u);
    dst[w_hi] = (dst[w_hi] & ~hi_mask) | (s[w_hi] & hi_mask);
  }
}
