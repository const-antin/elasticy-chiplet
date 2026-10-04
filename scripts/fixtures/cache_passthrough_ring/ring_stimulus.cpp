#include <cstdint>
#include <cstdlib>
extern "C" uint32_t ringMode() {
    const char *text = std::getenv("CACHE_RING_TEST_MODE");
    return text ? static_cast<uint32_t>(std::strtoul(text, nullptr, 10)) : 0;
}

extern "C" uint32_t dam_pmu_sets_limit() { return 128; }
extern "C" uint32_t dam_cache_l1_percent() { return 50; }
extern "C" uint32_t dam_cache_hints() {
    const char *text = std::getenv("CACHE_RING_HINTS");
    return text ? static_cast<uint32_t>(std::strtoul(text, nullptr, 10)) : 1;
}
extern "C" uint32_t dam_memory_variant() { return 0; }
