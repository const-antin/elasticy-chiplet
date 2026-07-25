//! `ReconfigurableMemoryUnit` (`src/SCU/elements/ReconfigurableMemoryUnit.bsv`).
//!
//! Group-standard wrapper around [`super::super::smu::Pmu`]: owns `NUM_PORTS`
//! physical input/output FIFOs and maps `BufferizeConfig`'s logical port
//! indices onto them, exactly like `ScalarUnit`/`MetaUnit`/`MatmulUnit`. Unlike
//! those, the wrapped [`Pmu`] holds state — its stored streams — that must
//! survive across reconfigurations (a token written under one config is read
//! back under a later one), so this wraps a single long-lived `Pmu` rather
//! than rebuilding one per `reconfigure()`. Since `Pmu`'s own ports are fixed
//! at construction, a one-FIFO-hop forward/return step (an inline
//! ingress/egress, like a group's own) re-targets them to whichever physical
//! port the current config selects.
//!
//! Per the project's current scope, this does not wire the PMU mesh/NoC
//! (`neighbor_in`/`neighbor_out`) or the BFS memory arbiter — `Pmu` already
//! abstracts physical tiering behind a single unbounded behavioural store.

use super::super::configs::BufferizeConfig;
use super::super::params::NUM_PORTS;
use super::super::smu::Pmu;
use super::super::types::{ChannelMessage, ChannelMessageBody, GlobalPortID};
use bsv_runtime::{Fifo, Module, Reg};
use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;

pub struct MemoryUnit {
    cfg: RefCell<Option<BufferizeConfig>>,
    pmu: Pmu,
    pmu_data_in: Rc<Fifo<ChannelMessage>>,
    pmu_token_in: Rc<Fifo<ChannelMessage>>,
    pmu_data_out: Rc<Fifo<ChannelMessage>>,
    pmu_token_out: Rc<Fifo<ChannelMessage>>,
    end_seen: Rc<Reg<bool>>,
    started: RefCell<bool>,
    inputs: Vec<Rc<Fifo<ChannelMessage>>>,
    outputs: Vec<Rc<Fifo<ChannelMessage>>>,
    /// Unbounded spill buffer for a `passthrough` bufferize (the credit-less
    /// cross-chip ingress). Incoming flits are absorbed here unconditionally
    /// so the ingress never backpressures the mesh delivery queue (which would
    /// deadlock against the on-chip resolution handshake it's simultaneously
    /// waiting on), then drained to the output as fast as it accepts them.
    passthrough_buf: RefCell<VecDeque<ChannelMessage>>,
}

impl MemoryUnit {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        id: GlobalPortID,
        pmu_data_in: Rc<Fifo<ChannelMessage>>,
        pmu_token_in: Rc<Fifo<ChannelMessage>>,
        pmu_data_out: Rc<Fifo<ChannelMessage>>,
        pmu_token_out: Rc<Fifo<ChannelMessage>>,
        end_seen: Rc<Reg<bool>>,
        inputs: Vec<Rc<Fifo<ChannelMessage>>>,
        outputs: Vec<Rc<Fifo<ChannelMessage>>>,
    ) -> Self {
        let pmu = Pmu::new(
            id,
            pmu_data_in.clone(),
            pmu_token_in.clone(),
            pmu_data_out.clone(),
            pmu_token_out.clone(),
        );
        MemoryUnit {
            cfg: RefCell::new(None),
            pmu,
            pmu_data_in,
            pmu_token_in,
            pmu_data_out,
            pmu_token_out,
            end_seen,
            started: RefCell::new(false),
            inputs,
            outputs,
            passthrough_buf: RefCell::new(VecDeque::new()),
        }
    }

    /// Retag which `GlobalPortID` this PMU's own emitted tokens/data carry --
    /// mirrors `IoUnit::set_id`/`MetaUnit::set_id`/`Pmu::set_id`.
    pub fn set_id(&self, id: GlobalPortID) {
        self.pmu.set_id(id);
    }

    /// Re-targets which physical ports feed/drain the PMU and applies the new
    /// `rank`/`evict_priority`/`accum_rank`/etc — but, unlike the other
    /// elements, never clears the PMU's stored streams (see module doc).
    /// Only the completion-tracking state (`end_seen`/`started`) resets.
    pub fn reconfigure(&self, cfg: Option<BufferizeConfig>) {
        let selected = cfg.is_some();
        self.pmu.reconfigure(cfg.clone());
        *self.cfg.borrow_mut() = cfg;
        self.end_seen.force(!selected);
        *self.started.borrow_mut() = false;
        self.passthrough_buf.borrow_mut().clear();
    }

    pub fn all_outputs_end_token_dequeued(&self) -> bool {
        if self.cfg.borrow().is_none() {
            return true;
        }
        *self.started.borrow() && self.end_seen.read()
    }

    /// Number of streams currently held in the PMU's store (test/debug aid).
    pub fn stored_streams(&self) -> usize {
        self.pmu.stored_streams()
    }

    /// See [`Pmu::readback_utilization`].
    pub fn readback_utilization(&self) -> (u64, u64, u64, u64) {
        self.pmu.readback_utilization()
    }

    /// See [`Pmu::store_input_availability`].
    pub fn store_input_availability(&self) -> (u64, u64) {
        self.pmu.store_input_availability()
    }
}

impl Module for MemoryUnit {
    fn eval(&self) {
        let cfg = match self.cfg.borrow().clone() {
            Some(c) => c,
            // Unconfigured PMU stage: pass every physical port straight through
            // (input i -> output i), exactly like the sibling `MetaUnit`/
            // `ScalarUnit` (`claimed_ports` empty => generic passthrough) and
            // like a BSV `Invalid` PMU stage. A group that uses a *later* stage
            // (e.g. a printer on `mu1`) but leaves the PMU stage `Invalid` must
            // still let its input reach that stage rather than stalling here.
            None => {
                for i in 0..self.inputs.len().min(self.outputs.len()) {
                    let src = &self.inputs[i];
                    let dst = &self.outputs[i];
                    if src.not_empty() && dst.not_full() {
                        dst.enq(src.first());
                        src.deq();
                    }
                }
                return;
            }
        };

        // Passthrough bufferize (credit-less cross-chip ingress): absorb the
        // incoming stream from `data_input_idx` into an unbounded spill buffer
        // *unconditionally* (never backpressuring the mesh — see
        // `passthrough_buf` doc), then drain it to `data_output_idx` as fast as
        // that port accepts. Ready immediately; tears down once the stream's
        // end token has been *emitted* downstream. The PMU store is bypassed.
        if cfg.passthrough {
            let src = &self.inputs[cfg.data_input_idx];
            if src.not_empty() {
                self.passthrough_buf.borrow_mut().push_back(src.first());
                src.deq();
                *self.started.borrow_mut() = true;
            }
            let dst = &self.outputs[cfg.data_output_idx];
            if dst.not_full() {
                if let Some(msg) = self.passthrough_buf.borrow_mut().pop_front() {
                    if let ChannelMessageBody::Inner((_, _, 1, _)) = &msg.body {
                        self.end_seen.write(true);
                    }
                    dst.enq(msg);
                }
            }
            return;
        }

        // Ingress: group-physical input ports -> PMU's fixed ports.
        let data_in = &self.inputs[cfg.data_input_idx];
        if data_in.not_empty() && self.pmu_data_in.not_full() {
            self.pmu_data_in.enq(data_in.first());
            data_in.deq();
            *self.started.borrow_mut() = true;
        }
        let token_in = &self.inputs[cfg.token_input_idx];
        if token_in.not_empty() && self.pmu_token_in.not_full() {
            self.pmu_token_in.enq(token_in.first());
            token_in.deq();
            *self.started.borrow_mut() = true;
        }

        // The PMU's own behavioural step (not separately registered with the
        // simulation — its ports are private to this wrapper, so calling it
        // directly here is exactly as safe/order-independent as it being its
        // own module).
        self.pmu.eval();

        // Egress: PMU's fixed ports -> group-physical output ports.
        let data_out = &self.outputs[cfg.data_output_idx];
        if self.pmu_data_out.not_empty() && data_out.not_full() {
            let msg = self.pmu_data_out.first();
            if let ChannelMessageBody::Inner((_, _, 1, _)) = &msg.body {
                self.end_seen.write(true);
            }
            data_out.enq(msg);
            self.pmu_data_out.deq();
        }
        let token_out = &self.outputs[cfg.token_output_idx];
        if self.pmu_token_out.not_empty() && token_out.not_full() {
            let msg = self.pmu_token_out.first();
            if let ChannelMessageBody::Inner((_, _, 1, _)) = &msg.body {
                self.end_seen.write(true);
            }
            token_out.enq(msg);
            self.pmu_token_out.deq();
        }

        // Passthrough: physical ports this PMU's own `BufferizeConfig`
        // doesn't claim (as either an input or output) forward unchanged,
        // mirroring `MetaUnit::eval`'s `claimed_ports` passthrough loop --
        // `MetaUnit`/`ScalarUnit`/`MatmulUnit` all have this, but this
        // wrapper never did, so a group that chains a `MetaUnit` stage
        // after this one on a port the PMU doesn't touch (e.g.
        // `packed_configs.rs`'s `config_13`, whose `Deparallelize` reads
        // physical port 1 straight from an external producer while `pmu1`
        // only claims ports 2/3/0) stalled that port's traffic forever, one
        // stage short of the consumer that actually wants it.
        for i in 0..NUM_PORTS {
            if i == cfg.data_input_idx
                || i == cfg.token_input_idx
                || i == cfg.data_output_idx
                || i == cfg.token_output_idx
            {
                continue;
            }
            if i >= self.inputs.len() || i >= self.outputs.len() {
                continue;
            }
            let src = &self.inputs[i];
            let dst = &self.outputs[i];
            if !src.not_empty() || !dst.not_full() {
                continue;
            }
            dst.enq(src.first());
            src.deq();
        }
    }

    fn name(&self) -> &str {
        "MemoryUnit"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hwsim::elasticy::params::NUM_PORTS;
    use crate::hwsim::elasticy::types::{ComputeType, Data, StreamID, Tile};
    use bsv_runtime::{Commit, Simulation};

    fn gid() -> GlobalPortID {
        GlobalPortID {
            sid: StreamID {
                id: 0,
                compute_type: ComputeType::PMU,
            },
            pid: 0,
        }
    }

    fn cfg() -> BufferizeConfig {
        BufferizeConfig {
            data_input_idx: 0,
            rank: 1,
            storage_limit: 16,
            token_output_idx: 1,
            token_input_idx: 1,
            data_output_idx: 0,
            evict_priority: None,
            accum_rank: None,
            self_loop_repeat: 0,
            self_loop_promotes: false,
            parallel: None,
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            passthrough: false,
        }
    }

    #[allow(clippy::type_complexity)]
    fn build(
        sim: &mut Simulation,
    ) -> (
        Rc<MemoryUnit>,
        Vec<Rc<Fifo<ChannelMessage>>>,
        Vec<Rc<Fifo<ChannelMessage>>>,
    ) {
        let inputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo()).collect();
        let outputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo()).collect();
        let mu = Rc::new(MemoryUnit::new(
            gid(),
            sim.fifo(),
            sim.fifo(),
            sim.fifo(),
            sim.fifo(),
            sim.reg(true),
            inputs.clone(),
            outputs.clone(),
        ));
        sim.add_module(mu.clone());
        (mu, inputs, outputs)
    }

    #[test]
    fn store_then_readback_through_group_physical_ports() {
        let mut sim = Simulation::new();
        let (mu, inputs, outputs) = build(&mut sim);
        mu.reconfigure(Some(cfg()));

        inputs[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(5)),
            1,
            1,
            0,
            gid(),
        ));
        inputs[0].commit();
        sim.run(3);

        assert!(
            outputs[1].not_empty(),
            "token emitted on the configured token_output_idx"
        );
        let tok = outputs[1].first();
        outputs[1].deq();
        outputs[1].commit();
        assert_eq!(mu.stored_streams(), 1);

        inputs[1].enq(tok);
        inputs[1].commit();
        let out0 = outputs[0].clone();
        let ok = sim.run_until(20, || out0.not_empty());
        assert!(ok, "read-back replays onto the configured data_output_idx");
        assert!(mu.all_outputs_end_token_dequeued());
    }

    #[test]
    fn store_persists_across_reconfigure() {
        let mut sim = Simulation::new();
        let (mu, inputs, _outputs) = build(&mut sim);
        mu.reconfigure(Some(cfg()));
        inputs[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(1)),
            1,
            1,
            0,
            gid(),
        ));
        inputs[0].commit();
        sim.run(3);
        assert_eq!(mu.stored_streams(), 1);

        // Reconfiguring (e.g. for the next program phase) must not wipe the
        // store — only a different `BufferizeConfig`'s I/O routing applies.
        mu.reconfigure(Some(cfg()));
        assert_eq!(
            mu.stored_streams(),
            1,
            "stored streams survive reconfiguration"
        );
    }
}
