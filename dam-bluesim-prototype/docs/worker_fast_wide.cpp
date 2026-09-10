// Experimental LD_PRELOAD override for the measured Bluesim runtime ABI.
// Keep destination width unchanged, exactly as the original word-copy loop.
#include "bs_wide_data.h"
#include <cstdint>
#include <cstring>

WideData& WideData::operator=(const WideData& source) {
    const unsigned words = numWords();
    if (!words || data == source.data) return *this;
    const size_t bytes = size_t(words) * sizeof(unsigned int);
    const uintptr_t dst = reinterpret_cast<uintptr_t>(data);
    const uintptr_t src = reinterpret_cast<uintptr_t>(source.data);
    const uintptr_t distance = dst > src ? dst - src : src - dst;
    if (distance < bytes) {
        // Preserve the original forward-loop behavior for partial overlap.
        for (unsigned i = 0; i < words; ++i) data[i] = source.data[i];
    } else {
        std::memcpy(data, source.data, bytes);
    }
    return *this;
}
