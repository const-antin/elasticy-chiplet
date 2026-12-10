//! Shared `Ingress`/`Egress` group adapters (`src/SCU/Groups/`'s common
//! pattern, factored out of [`super::super::groups::compute_direct`] so every group
//! reuses the same plumbing instead of re-deriving it).
//!
//! `Ingress` converts `Tag_Data` -> `Tag_Inner` on a matching `StreamID`, and
//! also implements BSV's `intercept_config_port0`: a `ChannelMessageBody::
//! ConfigFragment` arriving on port 0 is reassembled (by `idx`/`total`)
//! rather than forwarded as data. Once a burst completes, the reassembled
//! `Vec<u16>` is decoded straight back into a [`ReconfigurableAnyConfig`]
//! via [`FragmentCodec::decode`] (real per-field bit-packing — see
//! [`super::super::configs::SchedulableConfig::to_fragments`]) and applied via a
//! per-group closure. No side-channel lookup table is involved.
//!
//! `Egress` converts `Tag_Inner` -> `Tag_Data`, tagged with each port's
//! configured target, dropping or draining traffic for unmapped/stale ports.

use super::super::configs::{FragReader, FragmentCodec, ReconfigurableAnyConfig};
use super::super::types::{ChannelMessage, ChannelMessageBody, GlobalPortID, StreamID};
use bsv_runtime::{Fifo, Module};
use std::cell::RefCell;
use std::rc::Rc;

pub type Layer = Vec<Rc<Fifo<ChannelMessage>>>;

#[derive(Default)]
pub(crate) struct FragmentReassembler {
    buf: RefCell<Vec<u16>>,
}

impl FragmentReassembler {
    /// Feed one fragment; returns the reassembled buffer once `idx` reaches
    /// `total - 1` (and resets for the next burst). Resyncs (drops what's
    /// buffered) if `idx` doesn't match the next expected position, so a
    /// restarted burst can't corrupt a stale partial one.
    pub(crate) fn feed(&self, idx: u8, total: u8, payload: u16) -> Option<Vec<u16>> {
        let mut buf = self.buf.borrow_mut();
        if buf.len() != idx as usize {
            buf.clear();
        }
        buf.push(payload);
        if buf.len() == total as usize {
            Some(std::mem::take(&mut buf))
        } else {
            None
        }
    }
}

pub struct Ingress {
    id: Rc<RefCell<Option<StreamID>>>,
    recvs: Layer,
    internal0: Layer,
    reassembler: FragmentReassembler,
    apply: Box<dyn Fn(ReconfigurableAnyConfig)>,
}

impl Ingress {
    pub fn new(
        id: Rc<RefCell<Option<StreamID>>>,
        recvs: Layer,
        internal0: Layer,
        apply: Box<dyn Fn(ReconfigurableAnyConfig)>,
    ) -> Self {
        Ingress {
            id,
            recvs,
            internal0,
            reassembler: FragmentReassembler::default(),
            apply,
        }
    }
}

impl Module for Ingress {
    fn eval(&self) {
        let id = *self.id.borrow();
        for i in 0..self.recvs.len() {
            let src = &self.recvs[i];
            if !src.not_empty() {
                continue;
            }
            let msg = src.first();
            if i == 0 {
                if let ChannelMessageBody::ConfigFragment {
                    idx,
                    total,
                    payload,
                } = &msg.body
                {
                    if let Some(complete) = self.reassembler.feed(*idx, *total, *payload) {
                        let cfg = ReconfigurableAnyConfig::decode(&mut FragReader::new(&complete));
                        (self.apply)(cfg);
                    }
                    src.deq();
                    continue;
                }
            }
            let dst = &self.internal0[i];
            if !dst.not_full() {
                continue;
            }
            let enq = match (&msg.body, id) {
                (ChannelMessageBody::Data(t), Some(gid)) if msg.id.sid == gid => ChannelMessage {
                    body: ChannelMessageBody::Inner(t.clone()),
                    id: msg.id,
                    thread: msg.thread,
                },
                _ => msg.clone(),
            };
            dst.enq(enq);
            src.deq();
        }
    }
    fn name(&self) -> &str {
        "Ingress"
    }
}

pub struct Egress {
    id: Rc<RefCell<Option<StreamID>>>,
    targets: Rc<RefCell<[Option<GlobalPortID>; super::super::params::NUM_PORTS]>>,
    output_layer: Layer,
    sends: Layer,
}

impl Egress {
    pub fn new(
        id: Rc<RefCell<Option<StreamID>>>,
        targets: Rc<RefCell<[Option<GlobalPortID>; super::super::params::NUM_PORTS]>>,
        output_layer: Layer,
        sends: Layer,
    ) -> Self {
        Egress {
            id,
            targets,
            output_layer,
            sends,
        }
    }
}

impl Module for Egress {
    fn eval(&self) {
        let id = *self.id.borrow();
        let targets = *self.targets.borrow();
        for i in 0..self.output_layer.len() {
            let src = &self.output_layer[i];
            if !src.not_empty() {
                continue;
            }
            match targets[i] {
                Some(tgt) => {
                    let dst = &self.sends[i];
                    if !dst.not_full() {
                        continue;
                    }
                    let msg = src.first();
                    if let ChannelMessageBody::Inner(t) = &msg.body {
                        let matches_id = id.map(|g| msg.id.sid == g).unwrap_or(false);
                        if matches_id {
                            dst.enq(ChannelMessage {
                                body: ChannelMessageBody::Data(t.clone()),
                                id: tgt,
                                thread: msg.thread,
                            });
                            src.deq();
                        } else {
                            src.deq(); // drop stale
                        }
                    } else {
                        src.deq();
                    }
                }
                None => {
                    src.deq(); // No downstream consumer: drain.
                }
            }
        }
    }
    fn name(&self) -> &str {
        "Egress"
    }
}
