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
    /// Resolve a configured port index to a physical FIFO.
    ///
    /// `None` means the port is **unconnected**: `codegen_config.rs` emits
    /// `reserved_neighbor_port` (== `NUM_PORTS`) for any channel that
    /// `port_assignment` gave no lane to, which happens exactly when nothing in
    /// the graph produces or consumes it. Indexing the port arrays with that
    /// sentinel would panic.
    fn port<'a>(
        &self,
        ports: &'a [Rc<Fifo<ChannelMessage>>],
        idx: usize,
    ) -> Option<&'a Rc<Fifo<ChannelMessage>>> {
        ports.get(idx)
    }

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

        // Passthrough bufferize (credit-less cut-through FIFO): absorb the
        // incoming stream from `data_input_idx` into `passthrough_buf` (bounded
        // to `storage_limit & 0x7fff_ffff` tiles when bit 31 is set, otherwise
        // unbounded), then drain it to `data_output_idx` as fast as that port
        // accepts. Ready immediately; tears down once the stream's end token
        // has been *emitted* downstream. The PMU store is bypassed.
        if cfg.passthrough {
            let bounded_limit = if cfg.storage_limit & 0x8000_0000 != 0 {
                let limit = (cfg.storage_limit & 0x7fff_ffff) as usize;
                (limit > 0).then_some(limit)
            } else {
                None
            };
            if let Some(src) = self.port(&self.inputs, cfg.data_input_idx) {
                let can_accept = bounded_limit
                    .is_none_or(|limit| self.passthrough_buf.borrow().len() < limit);
                if src.not_empty() && can_accept {
                    self.passthrough_buf.borrow_mut().push_back(src.first());
                    src.deq();
                    *self.started.borrow_mut() = true;
                }
            }
            match self.port(&self.outputs, cfg.data_output_idx) {
                Some(dst) if !dst.not_full() => {}
                port => {
                    if let Some(msg) = self.passthrough_buf.borrow_mut().pop_front() {
                        if let ChannelMessageBody::Inner((_, _, 1, _)) = &msg.body {
                            self.end_seen.write(true);
                        }
                        if let Some(dst) = port {
                            dst.enq(msg);
                        }
                    }
                }
            }
            // Forward unclaimed physical ports unchanged so downstream stages
            // (e.g. Meta1..Meta3 after PMU in IO_3META_PMU) receive their
            // streams on other lanes.
            for i in 0..NUM_PORTS {
                if i == cfg.data_input_idx || i == cfg.data_output_idx {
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
            return;
        }

        // Ingress: group-physical input ports -> PMU's fixed ports. An
        // unconnected port (see `port` above) simply never supplies anything.
        if let Some(data_in) = self.port(&self.inputs, cfg.data_input_idx) {
            if data_in.not_empty() && self.pmu_data_in.not_full() {
                self.pmu_data_in.enq(data_in.first());
                data_in.deq();
                *self.started.borrow_mut() = true;
            }
        }
        let internal_tokens = cfg.self_loop_repeat > 0;
        if let Some(token_in) = self.port(&self.inputs, cfg.token_input_idx).filter(|_| !internal_tokens) {
            if token_in.not_empty() && self.pmu_token_in.not_full() {
                self.pmu_token_in.enq(token_in.first());
                token_in.deq();
                *self.started.borrow_mut() = true;
            }
        }

        // The PMU's own behavioural step (not separately registered with the
        // simulation — its ports are private to this wrapper, so calling it
        // directly here is exactly as safe/order-independent as it being its
        // own module).
        self.pmu.eval();

        // The PMU performs the repetitions itself, but still needs its stored
        // reference returned once. Mirror the BSV wrapper's internal capture:
        // no physical input/output FIFO or routing target is involved.
        if internal_tokens && self.pmu_token_out.not_empty() && self.pmu_token_in.not_full() {
            self.pmu_token_in.enq(self.pmu_token_out.first());
            self.pmu_token_out.deq();
        }

        // Egress: PMU's fixed ports -> group-physical output ports. A stream
        // whose port is unconnected is *discarded* rather than left to back up
        // -- nothing in the graph consumes it, and holding it would deadlock the
        // PMU behind a value no one will ever take. This matches `Egress`'s
        // `None => src.deq()` drain for an unmapped target lane.
        for (src, out_idx) in [
            (&self.pmu_data_out, cfg.data_output_idx),
            (&self.pmu_token_out, cfg.token_output_idx),
        ] {
            if internal_tokens && Rc::ptr_eq(src, &self.pmu_token_out) {
                continue;
            }
            if !src.not_empty() {
                continue;
            }
            match self.port(&self.outputs, out_idx) {
                Some(dst) if !dst.not_full() => continue,
                port => {
                    let msg = src.first();
                    if let ChannelMessageBody::Inner((_, _, 1, _)) = &msg.body {
                        self.end_seen.write(true);
                    }
                    if let Some(dst) = port {
                        dst.enq(msg);
                    }
                    src.deq();
                }
            }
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
                || i == cfg.data_output_idx
                || (!internal_tokens && (i == cfg.token_input_idx || i == cfg.token_output_idx))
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
    use crate::compiler::elasticy::params::NUM_PORTS;
    use crate::compiler::elasticy::types::{ComputeType, Data, StreamID, Tile};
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

    /// `codegen_config.rs` uses port index `NUM_PORTS` (its
    /// `reserved_neighbor_port`) to mean "this port is not connected to
    /// anything" -- emitted whenever a channel has no consumer and therefore no
    /// lane from `port_assignment`. Such a port must be treated as unconnected,
    /// not indexed into the physical port arrays.
    #[test]
    fn unconnected_port_index_is_tolerated() {
        let mut sim = Simulation::new();
        let (mu, inputs, outputs) = build(&mut sim);
        let mut c = cfg();
        c.token_output_idx = NUM_PORTS; // nothing consumes the token stream
        mu.reconfigure(Some(c));

        inputs[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(5)),
            1,
            1,
            0,
            gid(),
        ));
        inputs[0].commit();
        sim.run(3);

        // The unconnected token output is simply discarded; the connected data
        // path must keep working rather than the unit panicking.
        assert!(
            outputs.iter().all(|o| !o.not_empty()),
            "no physical port should carry the discarded token stream"
        );
        assert_eq!(mu.stored_streams(), 1, "the store still ran");
    }

    #[test]
    fn internal_pmu_loop_replays_without_claiming_physical_token_lanes() {
        for token_idx in [usize::MAX, 1] {
            let mut sim = Simulation::new();
            let (mu, inputs, outputs) = build(&mut sim);
            let mut c = cfg();
            c.self_loop_repeat = 3;
            c.self_loop_promotes = true;
            c.token_input_idx = token_idx;
            c.token_output_idx = token_idx;
            mu.reconfigure(Some(c));

            inputs[0].enq(ChannelMessage::inner(Data::Tile(Tile::from_scalar(7)), 1, 1, 0, gid()));
            inputs[0].commit();
            let bypass: Vec<_> = (1..NUM_PORTS).map(|i| {
                ChannelMessage::inner(Data::Ref((100 + i as u64, true)), 2, 1, 3, gid())
            }).collect();
            for i in 1..NUM_PORTS {
                inputs[i].enq(bypass[i - 1].clone());
                inputs[i].commit();
            }
            let mut data = Vec::new();
            for cycle in 0..60 {
                sim.run(1);
                // Backpressure on the replay output must not steal or corrupt
                // the unrelated same-stream references on reclaimed lanes.
                if cycle % 3 == 0 && outputs[0].not_empty() {
                    data.push(outputs[0].first());
                    outputs[0].deq();
                    outputs[0].commit();
                }
            }
            let expected: Vec<_> = (0..3).map(|r| {
                ChannelMessage::inner(Data::Tile(Tile::from_scalar(7)), if r == 2 { 2 } else { 1 },
                    if r == 2 { 1 } else { 0 }, 0, gid())
            }).collect();
            assert_eq!(data, expected, "exact replay payloads, stops and one end");
            assert_eq!(mu.stored_streams(), 0);
            assert!(mu.all_outputs_end_token_dequeued());
            for i in 1..NUM_PORTS {
                assert!(outputs[i].not_empty());
                assert_eq!(outputs[i].first(), bypass[i - 1]);
                assert!(!inputs[i].not_empty());
            }
        }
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
