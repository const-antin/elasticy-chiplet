//! Helpers for multithreaded operators built on a shared, thread-tagged FIFO.
//!
//! Messages from different threads are interleaved on one channel. To preserve
//! per-thread ordering while allowing cross-thread interleaving, an operator
//! services the *head-most* buffered message of the thread it selects.
//! [`head_per_thread`] locates that message for every thread; the operator then
//! inspects each candidate, builds an [`Availability`], asks its policy to pick
//! a thread, and dequeues that thread's head index via [`bsv_runtime::Fifo::deq_index`].

use crate::params::NUM_THREADS;
use crate::types::ChannelMessage;

/// For each thread, the index into `buffered` of that thread's head-most message
/// (the next one it must process), or `None` if the thread has no buffered
/// message. Messages tagged with an out-of-range thread are ignored.
///
/// Returning the *first* message per thread — regardless of its body — keeps
/// per-thread ordering strict: a thread whose head message an operator cannot
/// service simply does not advance, exactly as in the single-thread case.
pub fn head_per_thread(buffered: &[ChannelMessage]) -> [Option<usize>; NUM_THREADS] {
    let mut idx = [None; NUM_THREADS];
    for (i, m) in buffered.iter().enumerate() {
        let t = m.thread;
        if t < NUM_THREADS && idx[t].is_none() {
            idx[t] = Some(i);
        }
    }
    idx
}
