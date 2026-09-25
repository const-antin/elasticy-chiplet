//! Simple stream-manipulation operators with no internal buffering:
//! `Promote`, `Flatten`, `RepeatStatic`, plus the `Printer` sink and `Counter`
//! source. (`src/SCU/Operators/{Promote,Flatten,RepeatStatic,Printer,
//! HwSimCounter}.bsv`).

use super::super::configs::{
    CounterConfig, FlattenConfig, PrinterConfig, PromoteConfig, RepeatStaticConfig,
};
use super::super::params::NUM_THREADS;
use super::super::threading::head_per_thread;
use super::super::types::{ChannelMessage, ChannelMessageBody, Data, Tile};
use bsv_runtime::{Availability, Fifo, Module, Reg, RoundRobin, SchedulerPolicy};
use std::cell::RefCell;
use std::rc::Rc;

/// `Promote`: stop token += 1 for every message whose stop token >= rank.
pub struct Promote {
    cfg: RefCell<Option<PromoteConfig>>,
    inp: Rc<Fifo<ChannelMessage>>,
    out: Rc<Fifo<ChannelMessage>>,
}
impl Promote {
    pub fn new(inp: Rc<Fifo<ChannelMessage>>, out: Rc<Fifo<ChannelMessage>>) -> Self {
        Promote {
            cfg: RefCell::new(None),
            inp,
            out,
        }
    }
    pub fn reconfigure(&self, cfg: Option<PromoteConfig>) {
        *self.cfg.borrow_mut() = cfg;
    }
}
impl Module for Promote {
    fn eval(&self) {
        let cfg = match self.cfg.borrow().clone() {
            Some(c) => c,
            None => return,
        };
        if !self.inp.not_empty() || !self.out.not_full() {
            return;
        }
        let msg = self.inp.first();
        if let ChannelMessageBody::Inner((d, st, end, t_st)) = &msg.body {
            let new_st = if *st >= cfg.rank {
                st.wrapping_add(1)
            } else {
                *st
            };
            self.out.enq(
                ChannelMessage::inner(d.clone(), new_st, *end, *t_st, msg.id)
                    .with_thread(msg.thread),
            );
        }
        self.inp.deq();
    }
    fn name(&self) -> &str {
        "Promote"
    }
}

/// `Flatten`: stop token -= 1 for every message whose stop token >= rank.
pub struct Flatten {
    cfg: RefCell<Option<FlattenConfig>>,
    inp: Rc<Fifo<ChannelMessage>>,
    out: Rc<Fifo<ChannelMessage>>,
}
impl Flatten {
    pub fn new(inp: Rc<Fifo<ChannelMessage>>, out: Rc<Fifo<ChannelMessage>>) -> Self {
        Flatten {
            cfg: RefCell::new(None),
            inp,
            out,
        }
    }
    pub fn reconfigure(&self, cfg: Option<FlattenConfig>) {
        *self.cfg.borrow_mut() = cfg;
    }
}
impl Module for Flatten {
    fn eval(&self) {
        let cfg = match self.cfg.borrow().clone() {
            Some(c) => c,
            None => return,
        };
        if !self.inp.not_empty() || !self.out.not_full() {
            return;
        }
        let msg = self.inp.first();
        if let ChannelMessageBody::Inner((d, st, end, t_st)) = &msg.body {
            let new_st = if *st >= cfg.rank {
                st.wrapping_sub(1)
            } else {
                *st
            };
            self.out.enq(
                ChannelMessage::inner(d.clone(), new_st, *end, *t_st, msg.id)
                    .with_thread(msg.thread),
            );
        }
        self.inp.deq();
    }
    fn name(&self) -> &str {
        "Flatten"
    }
}

/// `RepeatStatic`: emit each input element `num_repeats` times, inserting
/// stop token 0 between copies and preserving the original stop/end token on
/// the final copy.
pub struct RepeatStatic {
    cfg: RefCell<Option<RepeatStaticConfig>>,
    /// Copies already emitted for the current input, banked per thread.
    count: [Rc<Reg<u16>>; NUM_THREADS],
    inp: Rc<Fifo<ChannelMessage>>,
    out: Rc<Fifo<ChannelMessage>>,
    policy: Box<dyn SchedulerPolicy>,
}
impl RepeatStatic {
    pub fn new(
        count: [Rc<Reg<u16>>; NUM_THREADS],
        inp: Rc<Fifo<ChannelMessage>>,
        out: Rc<Fifo<ChannelMessage>>,
    ) -> Self {
        RepeatStatic {
            cfg: RefCell::new(None),
            count,
            inp,
            out,
            policy: Box::new(RoundRobin::new()),
        }
    }
    pub fn reconfigure(&self, cfg: Option<RepeatStaticConfig>) {
        *self.cfg.borrow_mut() = cfg;
        for r in &self.count {
            r.force(0);
        }
    }
}
impl Module for RepeatStatic {
    fn eval(&self) {
        let cfg = match self.cfg.borrow().clone() {
            Some(c) => c,
            None => return,
        };
        if cfg.num_repeats == 0 {
            return;
        }
        // RepeatStatic emits every cycle it runs, so a thread is runnable iff its
        // head is an Inner message and the output has room.
        if !self.out.not_full() {
            return;
        }
        let buffered = self.inp.buffered();
        let head_idx = head_per_thread(&buffered);
        let mut avail = Availability::none();
        for t in 0..NUM_THREADS {
            if let Some(i) = head_idx[t] {
                if matches!(buffered[i].body, ChannelMessageBody::Inner(_)) {
                    avail.set(t);
                }
            }
        }
        let t = match self.policy.select(&avail) {
            Some(t) => t,
            None => return,
        };
        let idx = head_idx[t].expect("selected thread has a head message");
        let msg = &buffered[idx];
        if let ChannelMessageBody::Inner((d, st, end, t_st)) = &msg.body {
            let c = self.count[t].read();
            let last = c + 1 >= cfg.num_repeats;
            let (out_st, out_end) = if last { (*st, *end) } else { (0, 0) };
            // See `MetaUnit`'s `RepeatStatic`: only the last copy of a repeated
            // read-back token may deallocate its stream (dfsim's
            // `ref_message_for_repeat`).
            let out_data = match d {
                Data::Ref(r) => Data::Ref((r.0, if last { r.1 } else { false })),
                other => other.clone(),
            };
            self.out.enq(
                ChannelMessage::inner(out_data, out_st, out_end, *t_st, msg.id).with_thread(t),
            );
            if last {
                self.count[t].write(0);
                self.inp.deq_index(idx);
            } else {
                self.count[t].write(c + 1);
            }
        }
    }
    fn name(&self) -> &str {
        "RepeatStatic"
    }
}

/// `Printer`: terminal consumer that records each consumed message.
pub struct Printer {
    cfg: RefCell<Option<PrinterConfig>>,
    inp: Rc<Fifo<ChannelMessage>>,
    pub log: Rc<RefCell<Vec<ChannelMessage>>>,
}
impl Printer {
    pub fn new(inp: Rc<Fifo<ChannelMessage>>, log: Rc<RefCell<Vec<ChannelMessage>>>) -> Self {
        Printer {
            cfg: RefCell::new(None),
            inp,
            log,
        }
    }
    pub fn reconfigure(&self, cfg: Option<PrinterConfig>) {
        *self.cfg.borrow_mut() = cfg;
    }
}
impl Module for Printer {
    fn eval(&self) {
        if self.cfg.borrow().is_none() {
            return;
        }
        if self.inp.not_empty() {
            self.log.borrow_mut().push(self.inp.first());
            self.inp.deq();
        }
    }
    fn name(&self) -> &str {
        "Printer"
    }
}

/// `Counter` (HwSimCounter): free-running source emitting scalars 0..max, with
/// the end token set on the last element.
///
/// Single-threaded: as a pure source it has no input thread to inherit, so it
/// emits on thread 0. Per-thread counter sources are future work (would need a
/// banked `next` and a config listing active threads).
pub struct Counter {
    cfg: RefCell<Option<CounterConfig>>,
    next: Rc<Reg<u16>>,
    out: Rc<Fifo<ChannelMessage>>,
    id: super::super::types::GlobalPortID,
}
impl Counter {
    pub fn new(
        next: Rc<Reg<u16>>,
        out: Rc<Fifo<ChannelMessage>>,
        id: super::super::types::GlobalPortID,
    ) -> Self {
        Counter {
            cfg: RefCell::new(None),
            next,
            out,
            id,
        }
    }
    pub fn reconfigure(&self, cfg: Option<CounterConfig>) {
        *self.cfg.borrow_mut() = cfg;
        self.next.force(0);
    }
}
impl Module for Counter {
    fn eval(&self) {
        let cfg = match self.cfg.borrow().clone() {
            Some(c) => c,
            None => return,
        };
        let i = self.next.read();
        if i >= cfg.max {
            return;
        }
        if !self.out.not_full() {
            return;
        }
        let end = if i + 1 >= cfg.max { 1 } else { 0 };
        self.out.enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(i as i64)),
            0,
            end,
            0,
            self.id,
        ));
        self.next.write(i + 1);
    }
    fn name(&self) -> &str {
        "Counter"
    }
}
