//! `mkBinaryMap` (`src/SCU/Operators/BinaryMap.bsv`) — element-wise binary op on
//! two synchronized input streams (matching stop/end tokens), one output.

use super::super::configs::{compute_binary, BinaryMapConfig};
use super::super::types::{ChannelMessage, ChannelMessageBody, Data};
use bsv_runtime::{Fifo, Module};
use std::cell::RefCell;
use std::rc::Rc;

pub struct BinaryMap {
    cfg: RefCell<Option<BinaryMapConfig>>,
    a: Rc<Fifo<ChannelMessage>>,
    b: Rc<Fifo<ChannelMessage>>,
    out: Rc<Fifo<ChannelMessage>>,
}

impl BinaryMap {
    pub fn new(
        a: Rc<Fifo<ChannelMessage>>,
        b: Rc<Fifo<ChannelMessage>>,
        out: Rc<Fifo<ChannelMessage>>,
    ) -> Self {
        BinaryMap {
            cfg: RefCell::new(None),
            a,
            b,
            out,
        }
    }
    pub fn reconfigure(&self, cfg: Option<BinaryMapConfig>) {
        *self.cfg.borrow_mut() = cfg;
    }
}

impl Module for BinaryMap {
    fn eval(&self) {
        let cfg = match self.cfg.borrow().clone() {
            Some(c) => c,
            None => return,
        };
        if !self.a.not_empty() || !self.b.not_empty() || !self.out.not_full() {
            return;
        }
        let ma = self.a.first();
        let mb = self.b.first();
        if let (
            ChannelMessageBody::Inner((Data::Tile(ta), sta, ea, t_st_a)),
            ChannelMessageBody::Inner((Data::Tile(tb), stb, _eb, _t_st_b)),
        ) = (&ma.body, &mb.body)
        {
            // BSV asserts matching stop/end tokens; we trust the producer.
            debug_assert_eq!(sta, stb, "BinaryMap inputs must share a stop token");
            let out_tile = compute_binary(ta, tb, cfg.opc);
            self.out.enq(
                ChannelMessage::inner(Data::Tile(out_tile), *sta, *ea, *t_st_a, ma.id)
                    .with_thread(ma.thread),
            );
            self.a.deq();
            self.b.deq();
        }
    }
    fn name(&self) -> &str {
        "BinaryMap"
    }
}
