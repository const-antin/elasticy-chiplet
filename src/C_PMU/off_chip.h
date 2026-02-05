#include "pmu.h"

void offchip_store(PMU* p, TaggedTile t);
void offchip_upd_next(PMU* p, StorageAddr prev, StorageAddr next);
void offchip_buffer_init(PMU* p);
void offchip_pipeline_read(PMU* p, PipelineReadResult* result, bool dealloc);
// static inline void offchip_upd_next(PMU* p, StorageAddr prev, StorageAddr next) {
//     (void)prev;
//     // "Previous" in the ring is the element stored two steps before next_free:
//     // - after storing element i, next_free points to i+1
//     // - when linking prev->next, we want to write metadata for element i (hence -2)
//     PMU_BOUNDS_CHECK_I(p->buf.next_free, BUFFER_SIZE, "offchip_upd_next: next_free");
//     int raw_idx = (p->buf.next_free - 2);
//     int idx = raw_idx;
//     idx %= BUFFER_SIZE;
//     if (idx < 0) {
//         int before = idx;
//         idx += BUFFER_SIZE;
//         printf(PMU_PREFIX "offchip_upd_next: modulo wrap (%d -> %d) (next_free=%d, raw_idx=%d)\n",
//                PMU_COORDS(p), before, idx, p->buf.next_free, raw_idx);
//     }
//     PMU_BOUNDS_CHECK_I(idx, BUFFER_SIZE, "offchip_upd_next: idx");
//     p->buf.next_valid[idx] = true;
//     p->buf.next_ptr[idx] = next;
//     printf(PMU_PREFIX "Updating offchip buffer next pointer at index %d (next_free=%d)\n", PMU_COORDS(p), idx, p->buf.next_free);
// }

// static inline void offchip_buffer_init(PMU* p) {
//     memset(p->buf.next_valid, 0, sizeof(p->buf.next_valid));
//     p->buf.next_unread = 0;
//     p->buf.next_free = 0;
//     p->buf.count = 0;
// }

// void offchip_pipeline_read(PMU* p, PipelineReadResult* result, bool dealloc) {
//     int num_read = 0; 
//     printf(PMU_PREFIX "Beginning off-chip pipeline read with buffer count %d\n", PMU_COORDS(p), p->buf.count);
//     for (int i = 0; i < NUM_OFF_CHIP_PIPELINED; i++) {
//         printf(PMU_PREFIX "Off-chip pipeline read iteration %d with buffer count %d\n", PMU_COORDS(p), i, p->buf.count);
//         if (p->buf.count == 0) {
//             fprintf(stderr, "OffChipBuffer: ERROR - Buffer empty during pipeline read!\n");
//             abort();
//         }
//         PMU_BOUNDS_CHECK_I(p->buf.next_unread, BUFFER_SIZE, "offchip_pipeline_read: next_unread");
//         num_read++;
//         result->out[i] = p->buf.data[p->buf.next_unread];
//         result->next_valid[i] = p->buf.next_valid[p->buf.next_unread];
//         result->next_ptr[i] = p->buf.next_ptr[p->buf.next_unread];
//         if (dealloc) {
//             p->buf.next_valid[p->buf.next_unread] = false; // Mark as read
//         }
//         if (!p->buf.next_valid[p->buf.next_unread] || p->buf.next_ptr[p->buf.next_unread].set != -1) {
//             // No more data to read
//             printf(PMU_PREFIX "Off-chip pipeline read stopping at index %d with valid %d and next_ptr.set %d\n", PMU_COORDS(p), p->buf.next_unread, p->buf.next_valid[p->buf.next_unread], p->buf.next_ptr[p->buf.next_unread].set);
//             break;
//         }
//         p->buf.next_unread = (p->buf.next_unread + 1) % BUFFER_SIZE;
//         p->buf.count--;
//     }
//     PMU_SET(p, off_chip_load_num_read, 0);
//     PMU_SET(p, off_chip_load_num_total, num_read);
//     printf(PMU_PREFIX "Offchip pipeline read %d entries, buffer count now %d\n", PMU_COORDS(p), num_read, p->buf.count);
//     PMU_SET(p, off_chip_latency_counter, OFFCHIP_LATENCY);
// }