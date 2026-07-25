//! Demonstrates the real `Fabric`: two `Reconfigurable_COMPUTE_DIRECT` groups
//! placed at different mesh nodes, dispatched by the priority/order-index
//! `SchedulerCore` (multi-fragment bursts, not a direct `set_config` call),
//! and connected purely through the credit-gated interconnect — group A
//! processes an input stream and forwards each result to group B, which
//! prints what it received.
//!
//! Run with:  cargo run -p elasticy --example fabric_demo

use bsv_runtime::{Commit, Simulation};
use elasticy::configs::{
    AccumulateConfig, BroadcastConfig, Opcode, PrinterConfig, ReconfigurableAnyConfig,
    ReconfigurableComputeUnitConfig as Cu, ReconfigurableMetaUnitConfig as Mu, UnaryMapConfig,
};
use elasticy::fabric::Fabric;
use elasticy::groups::{ComputeDirect, ComputeDirectConfig};
use elasticy::params::NUM_PORTS;
use elasticy::types::{
    ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, Location, StreamID, Tile,
};
use std::time::Instant;

fn main() {
    let mut sim = Simulation::new();
    let fabric = Fabric::build(&mut sim, 4, 4);

    let group_a = ComputeDirect::build(&mut sim);
    let group_b = ComputeDirect::build(&mut sim);
    let loc_a = Location { x: 1, y: 0 };
    let loc_b = Location { x: 3, y: 2 };
    fabric.place(
        &mut sim,
        loc_a,
        group_a.recvs.clone(),
        group_a.sends.clone(),
        group_a.id.clone(),
    );
    fabric.place(
        &mut sim,
        loc_b,
        group_b.recvs.clone(),
        group_b.sends.clone(),
        group_b.id.clone(),
    );

    let sid_a = StreamID {
        id: 1,
        compute_type: ComputeType::CU,
    };
    let sid_b = StreamID {
        id: 2,
        compute_type: ComputeType::CU,
    };
    let gid_b0 = GlobalPortID { sid: sid_b, pid: 0 };

    let mut targets_a = [None; NUM_PORTS];
    targets_a[0] = Some(gid_b0);
    let mut bc_out = [None; NUM_PORTS];
    bc_out[0] = Some(0);

    println!("Placing group A at {loc_a:?} (UnaryMap(negate) -> Accum(rank 1) -> Broadcast)");
    println!("Placing group B at {loc_b:?} (passthrough -> Printer)");
    println!("Both dispatched through the CU SchedulerCore, not configured directly.\n");

    fabric.dispatch(
        ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
            id: sid_a,
            targets: targets_a,
            cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                opc: Opcode::NegateBf16,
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
                output_idx: bc_out,
            })),
            placement: Some(loc_a),
            order_index: 0,
        }),
        true,
    );
    fabric.dispatch(
        ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
            id: sid_b,
            targets: [None; NUM_PORTS],
            cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                opc: Opcode::Id,
                input_idx: 0,
                output_idx: 0,
            })),
            cu2: Some(Cu::UnaryMap(UnaryMapConfig {
                opc: Opcode::Id,
                input_idx: 0,
                output_idx: 0,
            })),
            mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
            placement: Some(loc_b),
            order_index: 0,
        }),
        true,
    );
    fabric.start();

    // Let the scheduler dispatch both configs (now real multi-fragment
    // bursts, one cycle per fragment) before feeding data.
    let cu = fabric.cu_scheduler.clone();
    sim.run_until(2000, || {
        cu.try_resolve(sid_a).is_some() && cu.try_resolve(sid_b).is_some()
    });
    sim.run(100); // settle the last config's burst fully

    let gid_a0 = GlobalPortID { sid: sid_a, pid: 0 };
    let raw = [(3i64, 0u8, 0u8), (4, 1, 1)];
    for &(v, st, end) in &raw {
        group_a.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(v)),
            st,
            end,
            0,
            gid_a0,
        ));
        group_a.recvs[0].commit();
        sim.run(1);
    }

    let log = group_b.printer_log.clone();
    let start = Instant::now();
    let ok = sim.run_until(3000, || !log.borrow().is_empty());
    let elapsed = start.elapsed().as_secs_f64();
    let cycles = sim.cycle();
    let cycles_per_second = if elapsed > 0.0 {
        cycles as f64 / elapsed
    } else {
        0.0
    };

    if ok {
        println!("Group B received (via scheduler + mesh, {cycles} cycles, {cycles_per_second:.2} cycles/s):");
        for m in log.borrow().iter() {
            if let ChannelMessageBody::Inner((Data::Tile(t), st, end, _)) = &m.body {
                println!("  value={:?} stop={st} end={end}", t.vals);
            }
        }
    } else {
        println!("Timed out after {cycles} cycles ({cycles_per_second:.2} cycles/s) without group B receiving anything.");
    }
}
