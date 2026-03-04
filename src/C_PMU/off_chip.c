#include "pmu.h"
#include "off_chip.h"

void offchip_store(PMU* p, TaggedTile t) {
    if (p->buf.count == BUFFER_SIZE) {
        fprintf(stderr, "OffChipBuffer: ERROR - Buffer full!\n");
        abort();
    }
    PMU_BOUNDS_CHECK_I(p->buf.next_free, BUFFER_SIZE, "offchip_store: next_free");
    p->buf.data[p->buf.next_free] = t;
    p->buf.count++;
    p->buf.next_free = (p->buf.next_free + 1) % BUFFER_SIZE;
    p->stats.ctr_offchip_tiles_written++;
}
void offchip_upd_next(PMU* p, StorageAddr prev, StorageAddr next) {
    // Use the actual frame index encoded in 'prev' to update metadata
    int idx = prev.frame;
    PMU_BOUNDS_CHECK_I(idx, BUFFER_SIZE, "offchip_upd_next: prev.frame");
    p->buf.next_valid[idx] = true;
    p->buf.next_ptr[idx] = next;
}

void offchip_buffer_init(PMU* p) {
    memset(p->buf.next_valid, 0, sizeof(p->buf.next_valid));
    p->buf.next_unread = 0;
    p->buf.next_free = 0;
    p->buf.count = 0;
}

void offchip_pipeline_read(PMU* p, PipelineReadResult* result, bool dealloc) {
    int num_read = 0; 
    for (int i = 0; i < NUM_OFF_CHIP_PIPELINED; i++) {
        if (p->buf.count == 0) {
            fprintf(stderr, "OffChipBuffer: ERROR - Buffer empty during pipeline read!\n");
            abort();
        }
        PMU_BOUNDS_CHECK_I(p->buf.next_unread, BUFFER_SIZE, "offchip_pipeline_read: next_unread");
        num_read++;
        result->out[i] = p->buf.data[p->buf.next_unread];
        result->next_valid[i] = p->buf.next_valid[p->buf.next_unread];
        result->next_ptr[i] = p->buf.next_ptr[p->buf.next_unread];
        if (!p->buf.next_valid[p->buf.next_unread] || p->buf.next_ptr[p->buf.next_unread].set != -1) {
            // No more data to read
            break;
        }
        if (dealloc) {
            p->buf.next_valid[p->buf.next_unread] = false;
            p->buf.count--;
        }
        p->buf.next_unread = (p->buf.next_unread + 1) % BUFFER_SIZE;
    }
    PMU_SET(p, off_chip_load_num_read, 0);
    PMU_SET(p, off_chip_load_num_total, num_read);
    p->stats.ctr_offchip_reads++;
    p->stats.ctr_offchip_tiles_read += num_read;
    PMU_PRINTF(PMU_PREFIX "Offchip pipeline read %d entries, buffer count now %d\n", PMU_COORDS(p), num_read, p->buf.count);
    WIRE_SET(p, off_chip_latency_counter, OFFCHIP_LATENCY);
}