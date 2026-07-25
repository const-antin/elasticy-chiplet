//! Thread scheduling for hardware-style multithreaded operators.
//!
//! An operator may host several *thread contexts* (one register bank per
//! thread). Each cycle the operator computes which threads could make progress
//! ([`Availability`]) and asks a [`SchedulerPolicy`] which one to run. This
//! keeps the *mechanism* (banked state, tagged messages) separate from the
//! *policy* (round-robin today, anything dynamic later).
//!
//! The engine stays decoupled from the concrete thread count: [`Availability`]
//! is a plain bitmask, so the `NUM_THREADS` constant lives entirely in the
//! consuming crate.

use std::cell::RefCell;

/// Identifies a thread context / register bank within an operator.
pub type ThreadId = usize;

/// The set of threads that can make progress in an operator this cycle.
///
/// A bitmask over thread ids — independent of any `NUM_THREADS` constant.
/// Bit `t` set means "thread `t` has input to service and somewhere to put the
/// result this cycle".
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Availability(u32);

impl Availability {
    /// An empty set (no thread runnable).
    pub fn none() -> Self {
        Availability(0)
    }

    /// Mark thread `t` as runnable.
    pub fn set(&mut self, t: ThreadId) {
        debug_assert!(t < 32, "ThreadId out of bitmask range");
        self.0 |= 1 << t;
    }

    /// True if thread `t` is runnable.
    pub fn is_runnable(&self, t: ThreadId) -> bool {
        self.0 & (1 << t) != 0
    }

    /// True if any thread is runnable.
    pub fn any(&self) -> bool {
        self.0 != 0
    }

    /// Iterate the runnable thread ids in ascending order.
    pub fn runnable_iter(&self) -> impl Iterator<Item = ThreadId> {
        let bits = self.0;
        (0..32).filter(move |t| bits & (1 << t) != 0)
    }
}

/// Decides which runnable thread an operator services this cycle.
///
/// Implementations may hold interior-mutable state (e.g. a round-robin
/// pointer). That state is private to the operator that owns the policy: it is
/// read and written only within that operator's own `eval`, never observed by
/// another module and never latched, so it does not affect the engine's
/// evaluation-order independence.
pub trait SchedulerPolicy {
    /// Pick one runnable thread to run this cycle, or `None` to idle.
    fn select(&self, avail: &Availability) -> Option<ThreadId>;
}

/// Round-robin over runnable threads: after serving thread `t`, prefer the next
/// runnable thread above `t` (wrapping). Idles (and does not advance) when
/// nothing is runnable.
pub struct RoundRobin {
    last: RefCell<ThreadId>,
}

impl RoundRobin {
    pub fn new() -> Self {
        RoundRobin {
            last: RefCell::new(0),
        }
    }
}

impl Default for RoundRobin {
    fn default() -> Self {
        Self::new()
    }
}

impl SchedulerPolicy for RoundRobin {
    fn select(&self, avail: &Availability) -> Option<ThreadId> {
        if !avail.any() {
            return None;
        }
        let last = *self.last.borrow();
        // Scan the 32 thread slots starting just after `last`, wrapping.
        let pick = (1..=32)
            .map(|step| (last + step) % 32)
            .find(|&t| avail.is_runnable(t))?;
        *self.last.borrow_mut() = pick;
        Some(pick)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn empty_availability_selects_none() {
        let rr = RoundRobin::new();
        assert_eq!(rr.select(&Availability::none()), None);
    }

    #[test]
    fn single_thread_always_selected() {
        let rr = RoundRobin::new();
        let mut a = Availability::none();
        a.set(0);
        for _ in 0..5 {
            assert_eq!(rr.select(&a), Some(0));
        }
    }

    #[test]
    fn two_threads_alternate() {
        let rr = RoundRobin::new();
        let mut a = Availability::none();
        a.set(0);
        a.set(1);
        // Starting from last=0, first pick is 1, then 0, then 1, ...
        assert_eq!(rr.select(&a), Some(1));
        assert_eq!(rr.select(&a), Some(0));
        assert_eq!(rr.select(&a), Some(1));
        assert_eq!(rr.select(&a), Some(0));
    }

    #[test]
    fn advances_past_served_thread() {
        let rr = RoundRobin::new();
        let mut a = Availability::none();
        a.set(2);
        a.set(3);
        assert_eq!(rr.select(&a), Some(2));
        assert_eq!(rr.select(&a), Some(3));
        assert_eq!(rr.select(&a), Some(2));
    }

    #[test]
    fn no_advance_when_idle() {
        let rr = RoundRobin::new();
        let mut a = Availability::none();
        a.set(1);
        assert_eq!(rr.select(&a), Some(1));
        // Idle cycle: must not move the pointer.
        assert_eq!(rr.select(&Availability::none()), None);
        // Add thread 0; since last is still 1, next pick wraps to 0.
        a.set(0);
        assert_eq!(rr.select(&a), Some(0));
    }

    #[test]
    fn runnable_iter_ascending() {
        let mut a = Availability::none();
        a.set(3);
        a.set(0);
        a.set(1);
        let got: Vec<_> = a.runnable_iter().collect();
        assert_eq!(got, vec![0, 1, 3]);
    }
}
