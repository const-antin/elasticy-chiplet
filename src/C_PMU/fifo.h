// fifo.h -----------------------------------------------------
#pragma once
#include <string.h>
#include "types.h"
#ifndef FIFO_CAP
#define FIFO_CAP 1024
#endif
typedef struct { Message buf[FIFO_CAP]; int h, t, n; } Fifo;

static inline void fifo_init (Fifo* q){ q->h=q->t=q->n=0; }
static inline bool fifo_empty(Fifo* q){ return q->n==0; }
static inline bool fifo_full (Fifo* q){ return q->n==FIFO_CAP; }
static inline bool fifo_enq  (Fifo* q, Message m){ if (fifo_full(q)) return false; q->buf[q->t]=m; q->t=(q->t+1)%FIFO_CAP; q->n++; return true; }
static inline bool fifo_peek (Fifo* q, Message* m){ if (fifo_empty(q)) return false; *m=q->buf[q->h]; return true; }
static inline bool fifo_deq  (Fifo* q, Message* m){ if (!fifo_peek(q,m)) return false; q->h=(q->h+1)%FIFO_CAP; q->n--; return true; }
