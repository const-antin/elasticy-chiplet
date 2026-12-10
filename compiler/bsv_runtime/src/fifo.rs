//! The size-2 FIFO: the sole inter-module connection mechanism.
//!
//! Read side (`not_empty`/`not_full`/`first`) observes committed,
//! start-of-cycle occupancy. Write side (`enq`/`deq`) stages an action that is
//! applied at `commit`. A FIFO holding one item may be both `enq`'d and `deq`'d
//! in the same cycle (room exists at start-of-cycle); commit applies the deq
//! before the enq. Depth 2 lets a producer stay exactly one cycle behind its
//! consumer, which is what makes connected modules latency-insensitive.
//!
//! Multithreading: the single consumer may dequeue a buffered item other than
//! the front via [`Fifo::deq_index`] (servicing the head-most message of a
//! chosen thread). [`Fifo::buffered`] exposes committed contents so the
//! consumer can decide. This stays single-consumer and preserves the
//! deq-before-enq commit order; `deq()` remains "dequeue the front".

use crate::primitives::Commit;
use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;

/// Default FIFO depth used for inter-stage connections.
pub const DEFAULT_DEPTH: usize = 2;

pub struct Fifo<T> {
    q: RefCell<VecDeque<T>>,
    cap: usize,
    staged_enq: RefCell<Option<T>>,
    /// Index of the buffered item staged for removal this cycle (`None` = no
    /// dequeue). `Some(0)` is the ordinary front dequeue.
    staged_deq: RefCell<Option<usize>>,
    /// Optional callback invoked when a flit is dequeued
    on_deq: Option<Rc<dyn Fn()>>,
}

impl<T: Clone> Fifo<T> {
    /// Create a FIFO of the default depth (2).
    pub fn new() -> Self {
        Self::with_capacity(DEFAULT_DEPTH)
    }

    /// Create a FIFO with an explicit capacity.
    pub fn with_capacity(cap: usize) -> Self {
        assert!(cap >= 1, "FIFO capacity must be >= 1");
        Fifo {
            q: RefCell::new(VecDeque::with_capacity(cap)),
            cap,
            staged_enq: RefCell::new(None),
            staged_deq: RefCell::new(None),
            on_deq: None,
        }
    }

    /// Set a callback to be invoked when a flit is dequeued.
    pub fn set_deq_callback(&mut self, callback: Rc<dyn Fn()>) {
        self.on_deq = Some(callback);
    }

    pub fn capacity(&self) -> usize {
        self.cap
    }

    /// Committed occupancy (start-of-cycle).
    pub fn len(&self) -> usize {
        self.q.borrow().len()
    }

    pub fn is_empty(&self) -> bool {
        self.q.borrow().is_empty()
    }

    /// True if there is an item to read this cycle.
    pub fn not_empty(&self) -> bool {
        !self.q.borrow().is_empty()
    }

    /// True if there is room to enqueue this cycle.
    pub fn not_full(&self) -> bool {
        self.q.borrow().len() < self.cap
    }

    /// Peek the head (committed) value. Panics if empty.
    pub fn first(&self) -> T {
        self.q
            .borrow()
            .front()
            .cloned()
            .expect("Fifo::first on empty FIFO")
    }

    /// Peek the head value, or `None` if empty.
    pub fn peek(&self) -> Option<T> {
        self.q.borrow().front().cloned()
    }

    /// Clone the committed (start-of-cycle) contents, front to back. Lets a
    /// consumer inspect buffered items to choose which thread to service.
    pub fn buffered(&self) -> Vec<T> {
        self.q.borrow().iter().cloned().collect()
    }

    /// Peek the committed item at index `i` (0 = front), or `None`.
    pub fn peek_at(&self, i: usize) -> Option<T> {
        self.q.borrow().get(i).cloned()
    }

    /// Stage an enqueue of `v`. Caller is responsible for having checked
    /// `not_full()`; staging two enqueues in one cycle is a usage bug.
    pub fn enq(&self, v: T) {
        let mut slot = self.staged_enq.borrow_mut();
        debug_assert!(slot.is_none(), "double enq in one cycle");
        *slot = Some(v);
    }

    /// True if an enqueue has already been staged this cycle. Lets a FIFO with
    /// multiple potential producers (e.g. a mesh injection slot fed by both a
    /// per-node uplink and a scheduler's config-dispatch injector) arbitrate:
    /// each producer yields for this cycle if another already claimed the slot.
    pub fn enq_staged(&self) -> bool {
        self.staged_enq.borrow().is_some()
    }

    /// Stage a dequeue of the front item. Caller is responsible for having
    /// checked `not_empty()`.
    pub fn deq(&self) {
        self.deq_index(0);
    }

    /// Stage a dequeue of the buffered item at index `i` (0 = front). Removing a
    /// non-front item is how a single consumer services the head-most message of
    /// a chosen thread out of FIFO order while preserving per-thread ordering.
    pub fn deq_index(&self, i: usize) {
        let mut slot = self.staged_deq.borrow_mut();
        debug_assert!(slot.is_none(), "double deq in one cycle");
        *slot = Some(i);
    }
}

impl<T: Clone> Default for Fifo<T> {
    fn default() -> Self {
        Self::new()
    }
}

impl<T: Clone> Commit for Fifo<T> {
    fn commit(&self) {
        let mut q = self.q.borrow_mut();
        // Deq applies before enq (preserves the depth-2 same-cycle invariant).
        if let Some(i) = self.staged_deq.borrow_mut().take() {
            let removed = q.remove(i);
            debug_assert!(removed.is_some(), "deq_index out of range");
            // Invoke dequeue callback if set (for flit counting, etc.)
            if let Some(callback) = &self.on_deq {
                callback();
            }
        }
        if let Some(v) = self.staged_enq.borrow_mut().take() {
            q.push_back(v);
        }
        assert!(
            q.len() <= self.cap,
            "FIFO overflow: enqueued while full (len {} > cap {})",
            q.len(),
            self.cap
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn enq_then_visible_next_cycle() {
        let f = Fifo::new();
        assert!(!f.not_empty());
        assert!(f.not_full());
        f.enq(42u32);
        // Not visible until commit.
        assert!(!f.not_empty());
        f.commit();
        assert!(f.not_empty());
        assert_eq!(f.first(), 42);
    }

    #[test]
    fn deq_applies_on_commit() {
        let f = Fifo::new();
        f.enq(1u32);
        f.commit();
        f.enq(2u32);
        f.deq();
        f.commit();
        // First item gone, second present.
        assert!(f.not_empty());
        assert_eq!(f.first(), 2);
    }

    #[test]
    fn simultaneous_enq_deq_on_one_occupied() {
        let f = Fifo::with_capacity(2);
        f.enq(10u32);
        f.commit();
        assert_eq!(f.len(), 1);
        // Occupancy 1, cap 2: both enq and deq are legal this cycle.
        assert!(f.not_empty());
        assert!(f.not_full());
        f.deq();
        f.enq(20u32);
        f.commit();
        assert_eq!(f.len(), 1);
        assert_eq!(f.first(), 20);
    }

    #[test]
    fn full_fifo_is_not_full_false() {
        let f = Fifo::with_capacity(2);
        f.enq(1u32);
        f.commit();
        f.enq(2u32);
        f.commit();
        assert_eq!(f.len(), 2);
        assert!(!f.not_full());
    }

    #[test]
    fn deq_index_removes_middle() {
        let f = Fifo::with_capacity(3);
        f.enq(1u32);
        f.commit();
        f.enq(2u32);
        f.commit();
        f.enq(3u32);
        f.commit();
        assert_eq!(f.buffered(), vec![1, 2, 3]);
        // Remove the middle item; front and back keep their order.
        f.deq_index(1);
        f.commit();
        assert_eq!(f.buffered(), vec![1, 3]);
    }

    #[test]
    fn deq_index_one_with_simultaneous_enq() {
        // Occupancy 2, cap 3: deq the head-most matching item and enq same cycle.
        let f = Fifo::with_capacity(3);
        f.enq(10u32);
        f.commit();
        f.enq(20u32);
        f.commit();
        assert_eq!(f.buffered(), vec![10, 20]);
        f.deq_index(0);
        f.enq(30u32);
        f.commit();
        assert_eq!(f.buffered(), vec![20, 30]);
    }

    #[test]
    #[should_panic(expected = "overflow")]
    fn overflow_panics() {
        let f = Fifo::with_capacity(1);
        f.enq(1u32);
        f.commit();
        // Ignore not_full and enq anyway -> overflow on commit.
        f.enq(2u32);
        f.commit();
    }
}
