// Drop-in ABI-compatible replacement for Bluesim's mem_alloc.o.
// Extends the single-threaded free-list pool from nWords <= 16 (512 bits)
// to nWords <= 256 (8192 bits), eliminating system new[]/delete[] calls
// for 1024-4096+ bit WideData temporaries.

#include <cstddef>
#include <cstring>

namespace {
constexpr unsigned int MAX_POOL_WORDS = 256;
bool g_initialized = false;
void* g_free_lists[MAX_POOL_WORDS + 1] = {nullptr};
}  // namespace

void init_mem_allocator() {
  if (g_initialized) return;
  std::memset(g_free_lists, 0, sizeof(g_free_lists));
  g_initialized = true;
}

void shutdown_mem_allocator() {
  if (!g_initialized) return;
  for (unsigned int i = 0; i <= MAX_POOL_WORDS; ++i) {
    void* p = g_free_lists[i];
    while (p) {
      void* next = *reinterpret_cast<void**>(p);
      delete[] static_cast<unsigned int*>(p);
      p = next;
    }
    g_free_lists[i] = nullptr;
  }
  g_initialized = false;
}

void* alloc_mem(unsigned int nWords) {
  if (nWords <= MAX_POOL_WORDS) {
    void* p = g_free_lists[nWords];
    if (p) {
      g_free_lists[nWords] = *reinterpret_cast<void**>(p);
      return p;
    }
  }
  // Ensure at least sizeof(void*) bytes (2 words on 64-bit) so freed blocks
  // can store the intrusive next pointer.
  unsigned int alloc_words = (nWords < 2u) ? 2u : nWords;
  return new unsigned int[alloc_words];
}

void free_mem(void* ptr, unsigned int nWords) {
  if (!ptr) return;
  if (nWords <= MAX_POOL_WORDS) {
    *reinterpret_cast<void**>(ptr) = g_free_lists[nWords];
    g_free_lists[nWords] = ptr;
    return;
  }
  delete[] static_cast<unsigned int*>(ptr);
}
