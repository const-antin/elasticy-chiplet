#include "pmu.h"

static inline void offchip_store(PMU* p, TaggedTile t) {
    if (p->buf.count == BUFFER_SIZE) {
        fprintf(stderr, "OffChipBuffer: ERROR - Buffer full!\n");
        abort();
    }
    p->buf.data[p->buf.next_free] = t;
    p->buf.count++;
    printf(PMU_PREFIX "Storing to offchip buffer with count %d\n", PMU_COORDS(p), p->buf.count);
    p->buf.next_free = (p->buf.next_free + 1) % BUFFER_SIZE;
}
static inline void offchip_upd_next(PMU* p, StorageAddr prev, StorageAddr next) {
    if (p->buf.next_free == 1) {
        p->buf.next_valid[BUFFER_SIZE - 1] = true;
        p->buf.next_ptr  [BUFFER_SIZE - 1] = next;
        return;
    }
    p->buf.next_valid[p->buf.next_free - 2] = true;
    p->buf.next_ptr  [p->buf.next_free - 2] = next;
    printf(PMU_PREFIX "Updating offchip buffer next pointer at index %d\n", PMU_COORDS(p), p->buf.next_free);
}

static inline void offchip_buffer_init(PMU* p) {
    memset(p->buf.next_valid, 0, sizeof(p->buf.next_valid));
    p->buf.next_unread = 0;
    p->buf.next_free = 0;
    p->buf.count = 0;
}

static inline void offchip_pipeline_read(PMU* p, PipelineReadResult* result, bool dealloc) {
    int num_read = 0; 
    for (int i = 0; i < NUM_OFF_CHIP_PIPELINED; i++) {
        if (p->buf.count == 0) {
            fprintf(stderr, "OffChipBuffer: ERROR - Buffer empty during pipeline read!\n");
            abort();
        }
        num_read++;
        result->out[i] = p->buf.data[p->buf.next_unread];
        result->next_valid[i] = p->buf.next_valid[p->buf.next_unread];
        result->next_ptr[i] = p->buf.next_ptr[p->buf.next_unread];
        if (dealloc) {
            p->buf.next_valid[p->buf.next_unread] = false; // Mark as read
        }
        if (!p->buf.next_valid[p->buf.next_unread] || p->buf.next_ptr[p->buf.next_unread].set != -1) {
            // No more data to read
            break;
        }
        p->buf.next_unread = (p->buf.next_unread + 1) % BUFFER_SIZE;
        p->buf.count--;
    }
    PMU_SET(p, off_chip_load_num_read, 0);
    PMU_SET(p, off_chip_load_num_total, num_read);
    printf(PMU_PREFIX "Offchip pipeline read %d entries, buffer count now %d\n", PMU_COORDS(p), num_read, p->buf.count);
    PMU_SET(p, off_chip_latency_counter, OFFCHIP_LATENCY);
}