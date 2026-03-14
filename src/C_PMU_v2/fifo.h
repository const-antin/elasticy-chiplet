// fifo.h -- internal message FIFOs for TransitLinks, NoC, load buffer
#pragma once
#include "types.h"
#include <assert.h>

#ifndef FIFO_CAP
#define FIFO_CAP 4
#endif

extern uint32_t fifo_epoch_v2;

typedef struct {
    Message  buf[FIFO_CAP];
    int      h, t, n;
    uint32_t last_write_epoch;
} Fifo;

static inline void fifo_init(Fifo* q) {
    q->h = q->t = q->n = 0;
    q->last_write_epoch = UINT32_MAX;
}

static inline bool fifo_empty(const Fifo* q) { return q->n == 0; }
static inline bool fifo_full(const Fifo* q)  { return q->n == FIFO_CAP; }

static inline bool fifo_enq_unchecked(Fifo* q, Message m) {
    if (fifo_full(q)) return false;
    q->buf[q->t] = m;
    q->t = (q->t + 1) % FIFO_CAP;
    q->n++;
    return true;
}

static inline bool fifo_peek(const Fifo* q, Message* m) {
    if (fifo_empty(q)) return false;
    *m = q->buf[q->h];
    return true;
}

static inline bool fifo_deq(Fifo* q, Message* m) {
    if (!fifo_peek(q, m)) return false;
    q->h = (q->h + 1) % FIFO_CAP;
    q->n--;
    return true;
}

static inline bool fifo_take_tag(Fifo* q, MsgTag tag, Message* out) {
    Message m;
    if (!fifo_peek(q, &m) || m.tag != tag) return false;
    fifo_deq(q, out);
    return true;
}

// Checked enqueue: asserts not full and at most one write per tick
#define fifo_enq(qptr, msg) \
    do { \
        Fifo* _q = (qptr); \
        assert(!fifo_full(_q) && "enqueue to full FIFO"); \
        assert(_q->last_write_epoch != fifo_epoch_v2 && "double write to FIFO in same cycle"); \
        _q->last_write_epoch = fifo_epoch_v2; \
        fifo_enq_unchecked(_q, (msg)); \
    } while (0)

// Pump: move messages from src to dst (used during commit and deliver)
static inline void fifo_pump(Fifo* src, Fifo* dst) {
    Message m;
    while (!fifo_empty(src) && !fifo_full(dst)) {
        fifo_deq(src, &m);
        fifo_enq_unchecked(dst, m);
    }
}

// Discard messages from a specific origin (for flush on reconfigure)
static inline void fifo_discard_from(Fifo* q, uint16_t ox, uint16_t oy) {
    int count = q->n;
    for (int i = 0; i < count; ++i) {
        Message m;
        fifo_deq(q, &m);
        if (m.origin_x != ox || m.origin_y != oy)
            fifo_enq_unchecked(q, m);
    }
}
