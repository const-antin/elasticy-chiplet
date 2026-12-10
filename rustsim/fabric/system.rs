//! Top-level system composition (`src/System/`, `mkModernHeteroSystem`) and a
//! `TopFPGAFSM`-style driver.
//!
//! This composes the ported subsystems into a runnable accelerator: an IO input
//! element streams a program's input tensor into a `Reconfigurable_COMPUTE_DIRECT`
//! tile, whose egress is collected by an IO output element. (The interconnect
//! mesh, handshake resolution, and PMU are validated in their own modules and in
//! [`super::system::tests`]; the reference program here uses the directly-wired
//! compute path so its output stream is fully deterministic and checkable
//! against a reference evaluator.)

use super::groups::{ComputeDirect, ComputeDirectConfig};
use super::types::{ChannelMessage, ChannelMessageBody, Data};
use bsv_runtime::{Fifo, Module, Simulation};
use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;

/// A reference program: a group configuration plus the input tensor stream
/// presented on port 0 (each element is `(tile, stop_token, end_token)`).
#[derive(Clone)]
pub struct Program {
    pub config: ComputeDirectConfig,
    pub inputs: Vec<ChannelMessage>,
}

/// IO input element: streams the program inputs onto the group's port-0 recv.
struct IoInput {
    pending: RefCell<VecDeque<ChannelMessage>>,
    out: Rc<Fifo<ChannelMessage>>,
}
impl Module for IoInput {
    fn eval(&self) {
        if self.out.not_full() {
            if let Some(m) = self.pending.borrow_mut().pop_front() {
                self.out.enq(m);
            }
        }
    }
    fn name(&self) -> &str {
        "IoInput"
    }
}

/// IO output element: collects everything the group emits on send port 0.
struct IoOutput {
    inp: Rc<Fifo<ChannelMessage>>,
    collected: Rc<RefCell<Vec<ChannelMessage>>>,
}
impl Module for IoOutput {
    fn eval(&self) {
        if self.inp.not_empty() {
            self.collected.borrow_mut().push(self.inp.first());
            self.inp.deq();
        }
    }
    fn name(&self) -> &str {
        "IoOutput"
    }
}

pub struct ModernHeteroSystem {
    pub group: Rc<ComputeDirect>,
    pub collected: Rc<RefCell<Vec<ChannelMessage>>>,
}

impl ModernHeteroSystem {
    /// Build the system inside `sim`.
    pub fn build(sim: &mut Simulation) -> Rc<ModernHeteroSystem> {
        let group = ComputeDirect::build(sim);
        let collected = Rc::new(RefCell::new(Vec::new()));
        let io_out = Rc::new(IoOutput {
            inp: group.sends[0].clone(),
            collected: collected.clone(),
        });
        sim.add_module(io_out);
        Rc::new(ModernHeteroSystem { group, collected })
    }

    /// `TopFPGAFSM`-style run: configure, stream the program inputs, and run
    /// until the group reports done (with a cycle cap). Returns the cycle count.
    pub fn run_program(&self, sim: &mut Simulation, program: Program, max_cycles: u64) -> u64 {
        self.group.set_config(program.config);
        let io_in = Rc::new(IoInput {
            pending: RefCell::new(program.inputs.into()),
            out: self.group.recvs[0].clone(),
        });
        sim.add_module(io_in);

        let g = self.group.clone();
        sim.run_until(max_cycles, || g.is_done());
        // Drain any in-flight outputs for a few extra cycles.
        sim.run(8);
        sim.cycle()
    }

    /// The data tiles collected at the IO output, in order.
    pub fn output_tiles(&self) -> Vec<Data> {
        self.collected
            .borrow()
            .iter()
            .filter_map(|m| match &m.body {
                ChannelMessageBody::Data((d, _, _, _))
                | ChannelMessageBody::Inner((d, _, _, _)) => Some(d.clone()),
                _ => None,
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::configs::{
        AccumulateConfig, BroadcastConfig, Opcode, ReconfigurableComputeUnitConfig as Cu,
        ReconfigurableMetaUnitConfig as Mu, UnaryMapConfig,
    };
    use crate::compiler::elasticy::params::NUM_PORTS;
    use crate::compiler::elasticy::types::{add_tile, ComputeType, GlobalPortID, StreamID, Tile};

    fn gid(sid: StreamID, pid: u32) -> GlobalPortID {
        GlobalPortID { sid, pid }
    }

    /// Reference evaluator: id-map then rank-`r` accumulate then passthrough.
    fn reference_accumulate(inputs: &[(i64, u8, u8)], rank: u8) -> Vec<Tile> {
        let mut out = Vec::new();
        let mut acc: Option<Tile> = None;
        for &(v, st, _end) in inputs {
            let t = Tile::from_scalar(v);
            let new = match &acc {
                Some(p) => add_tile(p, &t),
                None => t,
            };
            if st >= rank {
                out.push(new);
                acc = None;
            } else {
                acc = Some(new);
            }
        }
        out
    }

    #[test]
    fn reference_program_matches_reference_evaluator() {
        let mut sim = Simulation::new();
        let sys = ModernHeteroSystem::build(&mut sim);

        let sid = StreamID {
            id: 42,
            compute_type: ComputeType::CU,
        };
        let out_sid = StreamID {
            id: 99,
            compute_type: ComputeType::IO,
        };
        let mut targets = [None; NUM_PORTS];
        targets[0] = Some(gid(out_sid, 0));

        // Pipeline: UnaryMap(ID) -> Accum(rank 1) -> Broadcast to port 0.
        let mut bc_outputs = [None; NUM_PORTS];
        bc_outputs[0] = Some(0);
        let config = ComputeDirectConfig {
            id: sid,
            targets,
            cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                opc: Opcode::Id,
                input_idx: 0,
                output_idx: 0,
            })),
            cu2: Some(Cu::Accum(AccumulateConfig {
                opc: Opcode::AddBf16,
                rank: 1,
                init: 0,
                input_idx: 0,
                output_idx: 0,
            })),
            mu1: Some(Mu::Broadcast(BroadcastConfig {
                input_idx: 0,
                output_idx: bc_outputs,
            })),
            placement: None,
            order_index: 0,
        };

        // Input tensor: 3 reduction groups of 2 elements each.
        let raw = [
            (0i64, 0u8, 0u8),
            (1, 1, 0),
            (1, 0, 0),
            (1, 1, 0),
            (0, 0, 0),
            (1, 1, 1),
        ];
        let inputs: Vec<ChannelMessage> = raw
            .iter()
            .map(|&(v, st, end)| {
                ChannelMessage::data(Data::Tile(Tile::from_scalar(v)), st, end, 0, gid(sid, 0))
            })
            .collect();

        let cycles = sys.run_program(&mut sim, Program { config, inputs }, 1000);

        let expected = reference_accumulate(&raw, 1);
        let got: Vec<Tile> = sys
            .output_tiles()
            .into_iter()
            .filter_map(|d| match d {
                Data::Tile(t) => Some(t),
                _ => None,
            })
            .collect();

        assert_eq!(
            got, expected,
            "system output stream matches reference evaluator"
        );
        assert!(
            cycles > 0 && cycles < 1000,
            "completed within the cycle cap ({cycles})"
        );
    }
}
