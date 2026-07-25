//! A runnable demo program for the ported Elasticy accelerator.
//!
//! Builds a `ModernHeteroSystem` (IO input -> COMPUTE_DIRECT tile -> IO output),
//! configures the tile as a pipeline of UnaryMap(negate) -> Accum(rank 1) ->
//! Broadcast, streams an input tensor through it, and prints the output stream
//! and cycle count.
//!
//! Run with:  cargo run -p elasticy --example run_program

use bsv_runtime::Simulation;
use elasticy::configs::{
    AccumulateConfig, BroadcastConfig, Opcode, ReconfigurableComputeUnitConfig as Cu,
    ReconfigurableMetaUnitConfig as Mu, UnaryMapConfig,
};
use elasticy::params::NUM_PORTS;
use elasticy::system::{ModernHeteroSystem, Program};
use elasticy::types::{ChannelMessage, ComputeType, Data, GlobalPortID, StreamID, Tile};

fn main() {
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
    targets[0] = Some(GlobalPortID {
        sid: out_sid,
        pid: 0,
    });

    let mut bc_outputs = [None; NUM_PORTS];
    bc_outputs[0] = Some(0);

    // UnaryMap(ID) -> Accum(rank 1) -> Broadcast to output port 0.
    let config = elasticy::groups::ComputeDirectConfig {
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

    // Input tensor: three reduction groups of two elements each.
    // (value, stop_token, end_token) — stop_token >= rank (1) closes a group.
    let raw = [
        (3i64, 0u8, 0u8),
        (4, 1, 0),
        (5, 0, 0),
        (6, 1, 0),
        (7, 0, 0),
        (8, 1, 1),
    ];
    let inputs: Vec<ChannelMessage> = raw
        .iter()
        .map(|&(v, st, end)| {
            ChannelMessage::data(
                Data::Tile(Tile::from_scalar(v)),
                st,
                end,
                0,
                GlobalPortID { sid, pid: 0 },
            )
        })
        .collect();

    println!("Elasticy demo: UnaryMap(ID) -> Accum(rank 1) -> Broadcast");
    println!("Input stream (value, stop, end):");
    for r in &raw {
        println!("  {r:?}");
    }

    let cycles = sys.run_program(&mut sim, Program { config, inputs }, 1000);

    println!("\nOutput tiles (each = sum of one reduction group):");
    for (i, d) in sys.output_tiles().into_iter().enumerate() {
        match d {
            Data::Tile(t) => println!("  out[{i}] = {:?}", t.vals),
            other => println!("  out[{i}] = {other:?}"),
        }
    }
    println!("\nCompleted in {cycles} cycles.");
    let cycles_per_second = cycles as f64 / 1e-9; // cycles per nanosecond converted to per second
    println!("Cycles per second: {:.2e}", cycles_per_second);
}
