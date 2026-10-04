#include <cstdint>
#include <cstdio>
#include <cstdlib>
extern "C" uint32_t pmu_migration_patch_cycle(){const char* v=std::getenv("PMU_MIGRATION_PATCH_CYCLE");if(!v||!*v)return 0;char* end=nullptr;unsigned long n=std::strtoul(v,&end,10);if(*end||n>50000){std::fprintf(stderr,"invalid PMU_MIGRATION_PATCH_CYCLE\n");std::exit(2);}return n;}
