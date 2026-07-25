//! `mkUnaryMap` (`src/SCU/Operators/UnaryMap.bsv`) — apply a unary ALU op to
//! each tile, preserving stop/end tokens. Combinational in BSV; here it adds
//! one FIFO of latency.

use super::super::configs::{compute_unary, UnaryMapConfig};
use super::super::types::{ChannelMessage, ChannelMessageBody, Data};
use bsv_runtime::{Fifo, Module};
use std::cell::RefCell;
use std::rc::Rc;

pub struct UnaryMap {
    cfg: RefCell<Option<UnaryMapConfig>>,
    inp: Rc<Fifo<ChannelMessage>>,
    out: Rc<Fifo<ChannelMessage>>,
}

impl UnaryMap {
    pub fn new(inp: Rc<Fifo<ChannelMessage>>, out: Rc<Fifo<ChannelMessage>>) -> Self {
        UnaryMap {
            cfg: RefCell::new(None),
            inp,
            out,
        }
    }
    pub fn reconfigure(&self, cfg: Option<UnaryMapConfig>) {
        *self.cfg.borrow_mut() = cfg;
    }
}

impl Module for UnaryMap {
    fn eval(&self) {
        let cfg = match self.cfg.borrow().clone() {
            Some(c) => c,
            None => return,
        };
        if !self.inp.not_empty() || !self.out.not_full() {
            return;
        }
        let msg = self.inp.first();
        if let ChannelMessageBody::Inner((Data::Tile(t), st, end, t_st)) = &msg.body {
            let out_tile = compute_unary(t, cfg.opc);
            self.out.enq(
                ChannelMessage::inner(Data::Tile(out_tile), *st, *end, *t_st, msg.id)
                    .with_thread(msg.thread),
            );
            self.inp.deq();
        } else {
            self.inp.deq();
        }
    }
    fn name(&self) -> &str {
        "UnaryMap"
    }
}
