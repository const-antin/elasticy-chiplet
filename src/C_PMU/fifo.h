// fifo.h -----------------------------------------------------
#pragma once
#include <string.h>
#include "types.h"
#include <assert.h>
#include "bounds.h"
#ifndef FIFO_CAP
#define FIFO_CAP 128
#endif
#ifndef PMU_ASSERT_FIFO
#define PMU_ASSERT_FIFO(x) assert(x)
#endif

extern uint32_t fifo_epoch;
typedef struct { Message buf[FIFO_CAP]; int h, t, n; uint32_t last_write_epoch;} Fifo;

static inline void fifo_init (Fifo* q){ q->h=q->t=q->n=0; q->last_write_epoch=UINT32_MAX; }
static inline bool fifo_empty(Fifo* q){ return q->n==0; }
#define fifo_deq(qptr, msg)                                                  \
  (__extension__({                                                              \
    Fifo* __q = (qptr);                                                         \
    PMU_ASSERT_FIFO(!fifo_empty(__q) && "dequeue from empty FIFO");             \
    fifo_deq_impl(__q, (msg));                                               \
  }))
static inline bool fifo_full (Fifo* q){ return q->n==FIFO_CAP; }
static inline bool fifo_enq_impl  (Fifo* q, Message m){
  if (fifo_full(q)) return false;
  PMU_BOUNDS_CHECK_I(q->t, FIFO_CAP, "fifo_enq_impl: tail");
  q->buf[q->t]=m;
  q->t=(q->t+1)%FIFO_CAP;
  q->n++;
  return true;
}
static inline bool fifo_peek (Fifo* q, Message* m){
  if (fifo_empty(q)) return false;
  PMU_BOUNDS_CHECK_I(q->h, FIFO_CAP, "fifo_peek: head");
  *m=q->buf[q->h];
  return true;
}
static inline bool fifo_deq_impl  (Fifo* q, Message* m){ if (!fifo_peek(q,m)) return false; q->h=(q->h+1)%FIFO_CAP; q->n--; return true; }
static inline bool fifo_take_tag(Fifo* q, MsgTag t, Message* out){
    Message m; if (!fifo_peek(q,&m) || m.tag!=t) return false; fifo_deq(q,out); *out=m; return true;
}

// --- checked front-ends ---
#define fifo_enq(qptr, msg)                                                     \
  (__extension__({                                                              \
    Fifo* __q = (qptr);                                                         \
    PMU_ASSERT_FIFO(!fifo_full(__q) && "enqueue to full FIFO");                 \
    PMU_ASSERT_FIFO(__q->last_write_epoch != fifo_epoch &&                      \
                    "double write to FIFO in same cycle");                      \
    __q->last_write_epoch = fifo_epoch;                                         \
    fifo_enq_impl(__q, (msg));                                                  \
  }))
