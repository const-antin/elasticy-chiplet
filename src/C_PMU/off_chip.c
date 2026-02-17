#include "pmu.h"
#include "off_chip.h"

void offchip_store(PMU* p, TaggedTile t) {
    printf(PMU_PREFIX "offchip_store(p=%p, buf=%p, count@%p, next_free@%p) BEFORE: next_free=%d, count=%d\n", PMU_COORDS(p), (void*)p, (void*)&p->buf, (void*)&p->buf.count, (void*)&p->buf.next_free, p->buf.next_free, p->buf.count);
    if (p->buf.count == BUFFER_SIZE) {
        fprintf(stderr, "OffChipBuffer: ERROR - Buffer full!\n");
        abort();
    }
    PMU_BOUNDS_CHECK_I(p->buf.next_free, BUFFER_SIZE, "offchip_store: next_free");
    p->buf.data[p->buf.next_free] = t;
    p->buf.count++;
    printf(PMU_PREFIX "Storing to offchip buffer with count %d (p=%p)\n", PMU_COORDS(p), p->buf.count, (void*)p);
    p->buf.next_free = (p->buf.next_free + 1) % BUFFER_SIZE;
    printf(PMU_PREFIX "offchip_store AFTER: next_free=%d, count=%d\n", PMU_COORDS(p), p->buf.next_free, p->buf.count);
}
void offchip_upd_next(PMU* p, StorageAddr prev, StorageAddr next) {
    // Use the actual frame index encoded in 'prev' to update metadata
    int idx = prev.frame;
    PMU_BOUNDS_CHECK_I(idx, BUFFER_SIZE, "offchip_upd_next: prev.frame");
    p->buf.next_valid[idx] = true;
    p->buf.next_ptr[idx] = next;
    printf(PMU_PREFIX "Updating offchip buffer next pointer at index %d (prev.frame) -> next=(%d,%d) set=%d frame=%d\n",
           PMU_COORDS(p), idx, next.coords.x, next.coords.y, next.set, next.frame);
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
            p->buf.next_valid[p->buf.next_unread] = false; // Mark as read
        }
        p->buf.next_unread = (p->buf.next_unread + 1) % BUFFER_SIZE;
        p->buf.count--;
    }
    PMU_SET(p, off_chip_load_num_read, 0);
    PMU_SET(p, off_chip_load_num_total, num_read);
    printf(PMU_PREFIX "Offchip pipeline read %d entries, buffer count now %d\n", PMU_COORDS(p), num_read, p->buf.count);
    WIRE_SET(p, off_chip_latency_counter, OFFCHIP_LATENCY);
}