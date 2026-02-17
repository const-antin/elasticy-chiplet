#include "pmu.h"

void offchip_store(PMU* p, TaggedTile t);
void offchip_upd_next(PMU* p, StorageAddr prev, StorageAddr next);
void offchip_buffer_init(PMU* p);
void offchip_pipeline_read(PMU* p, PipelineReadResult* result, bool dealloc);