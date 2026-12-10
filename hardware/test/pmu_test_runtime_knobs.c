// Standalone regression defaults match an unrestricted DAM node.
#include <stdint.h>
uint32_t dam_pmu_sets_limit(void) { return 0; }
uint32_t dam_memory_variant(void) { return 0; }
