//! Port of the BSV `PackedConfigs`/`tiny_linear` program (from
//! `const-antin/elasticy@debug-pmu-deadlock-packedconfigs`, `debug/PackedConfigs.bsv`
//! + `src/System/ModernHeteroSystem.bsv`): 15 hand-crafted group configs (2
//! `IO_3META`, 8 `PMU_3META_COMPUTE`, 4 `MATMUL_0PRE_0POST`) forming a
//! 2-way-parallel GEMM pipeline, wired to exercise every newly-ported field --
//! `Parallelize`'s grid/lane routing and `Bufferize`'s `parallel` block-reshape
//! mode (`Linear_To_Blocked` / `Blocked_To_Linear`), `accum_rank`, and
//! `accum_reduces_t_st_level`.
//!
//! This mirrors *two* BSV testbenches, run in sequence:
//!
//! - `mkPackedConfigsSmoke` (`debug/PackedConfigs.bsv`) only pushes each
//!   config through an `InstructionEncoder` and closes it -- the Rust
//!   equivalent is [`SchedulableConfig::to_fragments`]/[`FragmentCodec::decode`]
//!   (real per-field bit-packing, the same path a group's `Ingress` decodes a
//!   dispatched burst through), so round-tripping every config through it and
//!   diffing the result is the direct equivalent of "touching" all 15 configs.
//! - `mkModernHeteroSystemTest` (`src/System/ModernHeteroSystem.bsv`) is what
//!   actually *runs* the program: it calls `sched_X.write_config(c, c.ready)`
//!   per instruction, `start()`s all 4 schedulers, then awaits `is_finished`
//!   on all of them -- exactly [`Fabric::dispatch`]/[`Fabric::start`]/
//!   [`elasticy::scheduler::SchedulerCore::is_finished`]. `config_0`/`config_1`
//!   (`ready = true`) autonomously self-drive via their `AR_Linear` address
//!   generators; every other config (`ready = false`) only gets dispatched
//!   once something downstream tries to resolve its `StreamID` through the
//!   scheduler, mirroring BSV's request/response resolution. No external data
//!   injection is needed.
//!
//! At `GRID_N = 4`, the real `ModernHeteroSystem`'s mesh is 9x10 (`HETERO_IC_WIDTH`/
//! `HEIGHT`) with 12 IO / 16 CU / 16 MMU / 36 PMU units scattered across it --
//! which is why this program's placements go up to `(8,9)`. This port's
//! `Fabric::build` sizes its per-class scheduler grids much smaller (from
//! `params.rs`), so this example uses [`Fabric::build_with_grids`] instead,
//! generously covering the full mesh for every class rather than replicating
//! the real system's exact scattered-placement formula (not needed here: we
//! only place the 15 physical resources this program actually addresses).
//!
//! A few BSV fields have no Rust equivalent by design, per the existing
//! `ArLinearConfig` port: `tensor_shape`, `transposed`, and `file_path_id`
//! are dropped (address generation only needs `out_shape`+`stride`, and
//! there's no on-disk weight file in this simulator). `RepeatConfig`'s own
//! `rank` sub-field is always equal to `Bufferize`'s top-level `rank` in this
//! program, so it collapses into `self_loop_repeat`/`self_loop_promotes`
//! without a separate field.
//!
//! Run with:  cargo run -p elasticy --example packed_configs

use bsv_runtime::Simulation;
use elasticy::configs::{
    ArLinearConfig, BufferizeConfig, DeparallelizeConfig, FragReader, FragmentCodec,
    GemmNodeConfig, ParallelConfig, ParallelMode, ParallelizeConfig, PrinterConfig,
    ReconfigurableAnyConfig, ReconfigurableIoUnitConfig, ReconfigurableMatmulUnitConfig as Mm,
    ReconfigurableMetaUnitConfig as Mu, SchedulableConfig,
};
use elasticy::fabric::Fabric;
use elasticy::groups::{
    Io3Meta, Io3MetaConfig, Matmul0Pre0Post, Matmul0Pre0PostConfig, Pmu3MetaCompute,
    Pmu3MetaComputeConfig,
};
use elasticy::params::NUM_PORTS;
use elasticy::trace::{write_log, Tracer};
use elasticy::types::{
    ChannelMessageBody, ComputeType, Data, GlobalPortID, Grid, Location, StreamID,
};
use elasticy::viz::build_dag_manifest;

fn sid(id: u32, ct: ComputeType) -> StreamID {
    StreamID {
        id,
        compute_type: ct,
    }
}
fn gport(id: u32, ct: ComputeType, pid: u32) -> GlobalPortID {
    GlobalPortID {
        sid: sid(id, ct),
        pid,
    }
}

// ---------------------------------------------------------------------------
// IO_3META: two AR_Linear address generators, each feeding a 2-way
// Parallelize into one PMU pair.
// ---------------------------------------------------------------------------

fn config_0() -> Io3MetaConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(0, ComputeType::PMU, 0));
    targets[1] = Some(gport(1, ComputeType::PMU, 1));
    let mut output_idx = [None; NUM_PORTS];
    output_idx[0] = Some(0);
    output_idx[1] = Some(1);
    Io3MetaConfig {
        id: sid(0, ComputeType::IO),
        targets,
        io1: Some(ReconfigurableIoUnitConfig::ArLinear(ArLinearConfig {
            output_idx: 0,
            out_shape: [1, 4, 4, 4, 4, 4, 0, 0],
            stride: [0, 64, 0, 16, 16, 1, 0, 0],
            ragged: [false; 8],
            ragged_extents: Default::default(),
        })),
        mu1: Some(Mu::Parallelize(ParallelizeConfig {
            input_idx: 0,
            output_idx,
            par_factor: 2,
            grid_rows: 4,
            grid_cols: 4,
        })),
        mu2: None,
        mu3: None,
        placement: Some(Location { x: 5, y: 9 }),
        order_index: 0,
    }
}

fn config_1() -> Io3MetaConfig {
    let mut targets = [None; NUM_PORTS];
    targets[2] = Some(gport(2, ComputeType::PMU, 2));
    targets[3] = Some(gport(3, ComputeType::PMU, 3));
    let mut output_idx = [None; NUM_PORTS];
    output_idx[0] = Some(2);
    output_idx[1] = Some(3);
    Io3MetaConfig {
        id: sid(1, ComputeType::IO),
        targets,
        io1: Some(ReconfigurableIoUnitConfig::ArLinear(ArLinearConfig {
            output_idx: 0,
            out_shape: [1, 4, 4, 4, 4, 4, 0, 0],
            stride: [0, 0, 16, 64, 16, 1, 0, 0],
            ragged: [false; 8],
            ragged_extents: Default::default(),
        })),
        mu1: Some(Mu::Parallelize(ParallelizeConfig {
            input_idx: 0,
            output_idx,
            par_factor: 2,
            grid_rows: 4,
            grid_cols: 4,
        })),
        mu2: None,
        mu3: None,
        placement: Some(Location { x: 7, y: 0 }),
        order_index: 0,
    }
}

// ---------------------------------------------------------------------------
// PMU_3META_COMPUTE (input side): 4 Bufferize units retiling each lane's
// input from linear to blocked layout ahead of the GEMM's 4 MMU tiles.
// ---------------------------------------------------------------------------

fn config_2() -> Pmu3MetaComputeConfig {
    let mut targets = [None; NUM_PORTS];
    targets[1] = Some(gport(0, ComputeType::PMU, 1));
    targets[3] = Some(gport(2, ComputeType::MMU, 3));
    Pmu3MetaComputeConfig {
        id: sid(0, ComputeType::PMU),
        targets,
        pmu1: Some(BufferizeConfig {
            data_input_idx: 0,
            rank: 3,
            storage_limit: 55,
            token_output_idx: 1,
            token_input_idx: 1,
            data_output_idx: 3,
            evict_priority: Some(5),
            accum_rank: None,
            self_loop_repeat: 2,
            self_loop_promotes: true,
            parallel: Some(ParallelConfig {
                n: 2,
                m: 2,
                rows_per_mgroup: 2,
                cols_per_chunk: 1,
                mode: ParallelMode::LinearToBlocked,
            }),
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            passthrough: false,
        }),
        mu1: None, // printer removed: route PMU data out to GEMM target
        mu2: None,
        mu3: None,
        cu1: None,
        placement: Some(Location { x: 1, y: 8 }),
        order_index: 0,
    }
}

fn config_3() -> Pmu3MetaComputeConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(1, ComputeType::PMU, 0));
    targets[2] = Some(gport(3, ComputeType::MMU, 2));
    Pmu3MetaComputeConfig {
        id: sid(1, ComputeType::PMU),
        targets,
        pmu1: Some(BufferizeConfig {
            data_input_idx: 1,
            rank: 3,
            storage_limit: 55,
            token_output_idx: 0,
            token_input_idx: 0,
            data_output_idx: 2,
            evict_priority: Some(5),
            accum_rank: None,
            self_loop_repeat: 2,
            self_loop_promotes: true,
            parallel: Some(ParallelConfig {
                n: 2,
                m: 2,
                rows_per_mgroup: 2,
                cols_per_chunk: 1,
                mode: ParallelMode::LinearToBlocked,
            }),
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            passthrough: false,
        }),
        mu1: None, // printer removed: route PMU data out to GEMM target
        mu2: None,
        mu3: None,
        cu1: None,
        placement: Some(Location { x: 7, y: 8 }),
        order_index: 0,
    }
}

fn config_4() -> Pmu3MetaComputeConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(2, ComputeType::PMU, 0));
    targets[1] = Some(gport(0, ComputeType::MMU, 1));
    Pmu3MetaComputeConfig {
        id: sid(2, ComputeType::PMU),
        targets,
        pmu1: Some(BufferizeConfig {
            data_input_idx: 2,
            rank: 4,
            storage_limit: 55,
            token_output_idx: 0,
            token_input_idx: 0,
            data_output_idx: 1,
            evict_priority: Some(6),
            accum_rank: None,
            self_loop_repeat: 2,
            self_loop_promotes: true,
            parallel: Some(ParallelConfig {
                n: 2,
                m: 2,
                rows_per_mgroup: 2,
                cols_per_chunk: 1,
                mode: ParallelMode::LinearToBlocked,
            }),
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            passthrough: false,
        }),
        mu1: None, // printer removed: route PMU data out to GEMM target
        mu2: None,
        mu3: None,
        cu1: None,
        placement: Some(Location { x: 4, y: 5 }),
        order_index: 0,
    }
}

fn config_5() -> Pmu3MetaComputeConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(3, ComputeType::PMU, 0));
    targets[1] = Some(gport(1, ComputeType::MMU, 1));
    Pmu3MetaComputeConfig {
        id: sid(3, ComputeType::PMU),
        targets,
        pmu1: Some(BufferizeConfig {
            data_input_idx: 3,
            rank: 4,
            storage_limit: 55,
            token_output_idx: 0,
            token_input_idx: 0,
            data_output_idx: 1,
            evict_priority: Some(6),
            accum_rank: None,
            self_loop_repeat: 2,
            self_loop_promotes: true,
            parallel: Some(ParallelConfig {
                n: 2,
                m: 2,
                rows_per_mgroup: 2,
                cols_per_chunk: 1,
                mode: ParallelMode::LinearToBlocked,
            }),
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            passthrough: false,
        }),
        mu1: None, // printer removed: route PMU data out to GEMM target
        mu2: None,
        mu3: None,
        cu1: None,
        placement: Some(Location { x: 8, y: 7 }),
        order_index: 0,
    }
}

// ---------------------------------------------------------------------------
// MATMUL_0PRE_0POST: the 2x2 systolic GEMM node grid.
// ---------------------------------------------------------------------------

fn config_6() -> Matmul0Pre0PostConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(1, ComputeType::MMU, 0));
    targets[2] = Some(gport(2, ComputeType::MMU, 2));
    Matmul0Pre0PostConfig {
        id: sid(0, ComputeType::MMU),
        targets,
        mm1: Some(Mm::GemmNode(GemmNodeConfig {
            a_input_idx: 0,
            b_input_idx: 1,
            c_input_idx: 2,
            a_output_idx: 1,
            b_output_idx: 2,
            c_output_idx: 0,
            num_weight_loads: 2,
            size: 2,
            is_left: true,
            is_top: true,
        })),
        cu1: None,
        placement: Some(Location { x: 1, y: 5 }),
        order_index: 0,
    }
}

fn config_7() -> Matmul0Pre0PostConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(3, ComputeType::MMU, 0));
    targets[3] = Some(gport(4, ComputeType::PMU, 3));
    Matmul0Pre0PostConfig {
        id: sid(1, ComputeType::MMU),
        targets,
        mm1: Some(Mm::GemmNode(GemmNodeConfig {
            a_input_idx: 2,
            b_input_idx: 1,
            c_input_idx: 0,
            a_output_idx: 1,
            b_output_idx: 0,
            c_output_idx: 3,
            num_weight_loads: 2,
            size: 2,
            is_left: false,
            is_top: true,
        })),
        cu1: None,
        placement: Some(Location { x: 5, y: 7 }),
        order_index: 0,
    }
}

fn config_8() -> Matmul0Pre0PostConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(0, ComputeType::MMU, 0));
    targets[1] = Some(gport(3, ComputeType::MMU, 1));
    Matmul0Pre0PostConfig {
        id: sid(2, ComputeType::MMU),
        targets,
        mm1: Some(Mm::GemmNode(GemmNodeConfig {
            a_input_idx: 3,
            b_input_idx: 2,
            c_input_idx: 0,
            a_output_idx: 0,
            b_output_idx: 2,
            c_output_idx: 1,
            num_weight_loads: 1,
            size: 2,
            is_left: true,
            is_top: false,
        })),
        cu1: None,
        placement: Some(Location { x: 1, y: 7 }),
        order_index: 0,
    }
}

fn config_9() -> Matmul0Pre0PostConfig {
    let mut targets = [None; NUM_PORTS];
    targets[1] = Some(gport(5, ComputeType::PMU, 1));
    targets[2] = Some(gport(1, ComputeType::MMU, 2));
    Matmul0Pre0PostConfig {
        id: sid(3, ComputeType::MMU),
        targets,
        mm1: Some(Mm::GemmNode(GemmNodeConfig {
            a_input_idx: 2,
            b_input_idx: 0,
            c_input_idx: 1,
            a_output_idx: 2,
            b_output_idx: 0,
            c_output_idx: 1,
            num_weight_loads: 1,
            size: 2,
            is_left: false,
            is_top: false,
        })),
        cu1: None,
        placement: Some(Location { x: 3, y: 7 }),
        order_index: 0,
    }
}

// ---------------------------------------------------------------------------
// PMU_3META_COMPUTE (output side): 4 Bufferize units retiling the GEMM's
// blocked output back to linear, accumulating across the K/weight-load
// dimension (`accum_rank`), then a final Deparallelize merging the two lanes
// ahead of the sink.
// ---------------------------------------------------------------------------

fn config_10() -> Pmu3MetaComputeConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(4, ComputeType::PMU, 0));
    targets[2] = Some(gport(6, ComputeType::PMU, 2));
    Pmu3MetaComputeConfig {
        id: sid(4, ComputeType::PMU),
        targets,
        pmu1: Some(BufferizeConfig {
            data_input_idx: 3,
            rank: 2,
            storage_limit: 510,
            token_output_idx: 0,
            token_input_idx: 0,
            data_output_idx: 2,
            evict_priority: Some(5),
            accum_rank: Some(3),
            self_loop_repeat: 0,
            self_loop_promotes: false,
            parallel: Some(ParallelConfig {
                n: 4,
                m: 2,
                rows_per_mgroup: 2,
                cols_per_chunk: 1,
                mode: ParallelMode::BlockedToLinear,
            }),
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            passthrough: false,
        }),
        // printer removed: it tapped input_idx=3 but the PMU emits on
        // data_output_idx=2 (-> config_12), so it never received data and
        // blocked termination
        mu1: None,
        mu2: None,
        mu3: None,
        cu1: None,
        placement: Some(Location { x: 5, y: 4 }),
        order_index: 0,
    }
}

fn config_11() -> Pmu3MetaComputeConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(5, ComputeType::PMU, 0));
    targets[3] = Some(gport(7, ComputeType::PMU, 3));
    Pmu3MetaComputeConfig {
        id: sid(5, ComputeType::PMU),
        targets,
        pmu1: Some(BufferizeConfig {
            data_input_idx: 1,
            rank: 2,
            storage_limit: 510,
            token_output_idx: 0,
            token_input_idx: 0,
            data_output_idx: 3,
            evict_priority: Some(5),
            accum_rank: Some(3),
            self_loop_repeat: 0,
            self_loop_promotes: false,
            parallel: Some(ParallelConfig {
                n: 4,
                m: 2,
                rows_per_mgroup: 2,
                cols_per_chunk: 1,
                mode: ParallelMode::BlockedToLinear,
            }),
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            passthrough: false,
        }),
        // printer removed: it tapped input_idx=1 but the PMU emits on
        // data_output_idx=3 (-> config_13), so it never received data and
        // blocked termination
        mu1: None,
        mu2: None,
        mu3: None,
        cu1: None,
        placement: Some(Location { x: 3, y: 6 }),
        order_index: 0,
    }
}

fn config_12() -> Pmu3MetaComputeConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(6, ComputeType::PMU, 0));
    targets[1] = Some(gport(7, ComputeType::PMU, 1));
    Pmu3MetaComputeConfig {
        id: sid(6, ComputeType::PMU),
        targets,
        pmu1: Some(BufferizeConfig {
            data_input_idx: 2,
            rank: 2,
            storage_limit: 510,
            token_output_idx: 0,
            token_input_idx: 0,
            data_output_idx: 1,
            evict_priority: Some(4),
            accum_rank: Some(3),
            self_loop_repeat: 0,
            self_loop_promotes: false,
            parallel: None,
            accum_reduces_t_st_level: true,
            token_promotes_t_st_level: false,
            passthrough: false,
        }),
        mu1: None,
        mu2: None,
        mu3: None,
        cu1: None,
        placement: Some(Location { x: 5, y: 2 }),
        order_index: 0,
    }
}

fn config_13() -> Pmu3MetaComputeConfig {
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gport(2, ComputeType::IO, 0));
    targets[2] = Some(gport(7, ComputeType::PMU, 2));
    Pmu3MetaComputeConfig {
        id: sid(7, ComputeType::PMU),
        targets,
        pmu1: Some(BufferizeConfig {
            data_input_idx: 3,
            rank: 2,
            storage_limit: 510,
            token_output_idx: 2,
            token_input_idx: 2,
            data_output_idx: 0,
            evict_priority: Some(4),
            accum_rank: Some(3),
            self_loop_repeat: 0,
            self_loop_promotes: false,
            parallel: None,
            accum_reduces_t_st_level: true,
            token_promotes_t_st_level: false,
            passthrough: false,
        }),
        mu1: Some(Mu::Deparallelize(DeparallelizeConfig {
            input_idx: [1, 0],
            output_idx: 0,
        })),
        mu2: None,
        mu3: None,
        cu1: None,
        placement: Some(Location { x: 3, y: 2 }),
        order_index: 0,
    }
}

// ---------------------------------------------------------------------------
// IO_3META: the sink -- prints whatever the last PMU's Deparallelize merges.
// ---------------------------------------------------------------------------

fn config_14() -> Io3MetaConfig {
    Io3MetaConfig {
        id: sid(2, ComputeType::IO),
        targets: [None; NUM_PORTS],
        io1: None,
        mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
        mu2: None,
        mu3: None,
        placement: Some(Location { x: 0, y: 3 }),
        order_index: 0,
    }
}

/// The 15 instructions in `mkPackedConfigsSmoke`'s dispatch order, each
/// tagged with its BSV `ready` field (the `Fabric::dispatch`/`write_config`
/// second argument, not part of the config struct itself).
fn instructions() -> Vec<(&'static str, bool, ReconfigurableAnyConfig)> {
    vec![
        (
            "config_0",
            true,
            ReconfigurableAnyConfig::Io3Meta(config_0()),
        ),
        (
            "config_1",
            true,
            ReconfigurableAnyConfig::Io3Meta(config_1()),
        ),
        (
            "config_2",
            false,
            ReconfigurableAnyConfig::Pmu3MetaCompute(config_2()),
        ),
        (
            "config_3",
            false,
            ReconfigurableAnyConfig::Pmu3MetaCompute(config_3()),
        ),
        (
            "config_4",
            false,
            ReconfigurableAnyConfig::Pmu3MetaCompute(config_4()),
        ),
        (
            "config_5",
            false,
            ReconfigurableAnyConfig::Pmu3MetaCompute(config_5()),
        ),
        (
            "config_6",
            false,
            ReconfigurableAnyConfig::Matmul0Pre0Post(config_6()),
        ),
        (
            "config_7",
            false,
            ReconfigurableAnyConfig::Matmul0Pre0Post(config_7()),
        ),
        (
            "config_8",
            false,
            ReconfigurableAnyConfig::Matmul0Pre0Post(config_8()),
        ),
        (
            "config_9",
            false,
            ReconfigurableAnyConfig::Matmul0Pre0Post(config_9()),
        ),
        (
            "config_10",
            false,
            ReconfigurableAnyConfig::Pmu3MetaCompute(config_10()),
        ),
        (
            "config_11",
            false,
            ReconfigurableAnyConfig::Pmu3MetaCompute(config_11()),
        ),
        (
            "config_12",
            false,
            ReconfigurableAnyConfig::Pmu3MetaCompute(config_12()),
        ),
        (
            "config_13",
            false,
            ReconfigurableAnyConfig::Pmu3MetaCompute(config_13()),
        ),
        (
            "config_14",
            false,
            ReconfigurableAnyConfig::Io3Meta(config_14()),
        ),
    ]
}

/// Phase 1, mirroring `mkPackedConfigsSmoke`: push every config through the
/// real fragment encoder/decoder and diff the result.
fn run_encoder_smoke() {
    let instructions = instructions();
    println!("== Phase 1: InstructionEncoder smoke (mkPackedConfigsSmoke) ==");
    println!(
        "writing {} instructions through the fragment encoder\n",
        instructions.len()
    );

    let mut total_fragments = 0usize;
    for (idx, (name, ready, cfg)) in instructions.into_iter().enumerate() {
        let frags = cfg.to_fragments();
        let decoded = ReconfigurableAnyConfig::decode(&mut FragReader::new(&frags));
        assert_eq!(
            format!("{decoded:?}"),
            format!("{cfg:?}"),
            "config {idx} ({name}) did not round-trip through FragmentCodec"
        );
        total_fragments += frags.len();
        println!(
            "[{idx:>2}] {name:<10} {:>4} fragments  ready={ready:<5}  round-trip OK",
            frags.len()
        );
    }
    println!(
        "\ntouched all configs (0..15) -- {total_fragments} total fragments encoded/decoded\n"
    );
}

/// Phase 2, mirroring `mkModernHeteroSystemTest`: dispatch every config onto
/// a real `Fabric`, start all 4 schedulers, and await completion.
fn run_fabric(sim: &mut Simulation) {
    println!("== Phase 2: ModernHeteroSystemTest (dispatch through the real Fabric) ==");

    const TRACE_PATH: &str = "packed_configs_trace.json";
    let tracer = Tracer::new();

    // Mesh + scheduler grids generously sized to cover every placement this
    // program uses (up to x=8,y=9) -- see the module doc for why this needs
    // `build_with_grids` instead of the smaller `Fabric::build` default.
    let full_grid = Grid::new(9, 10);
    let fabric = Fabric::build_traced_with_grids(
        sim,
        9,
        10,
        full_grid,
        full_grid,
        full_grid,
        full_grid,
        tracer.clone(),
    );

    // One physical group per placement this program addresses (3 IO_3META, 8
    // PMU_3META_COMPUTE, 4 MATMUL_0PRE_0POST), mirroring ModernHeteroSystem's
    // per-class unit vectors -- just scoped to the 15 resources actually used
    // here instead of the real system's full 12/16/16/36-unit grid.
    let io_source_a = Io3Meta::build(sim);
    let io_source_b = Io3Meta::build(sim);
    let io_sink = Io3Meta::build(sim);
    for (g, loc) in [
        (&io_source_a, Location { x: 5, y: 9 }),
        (&io_source_b, Location { x: 7, y: 0 }),
        (&io_sink, Location { x: 0, y: 3 }),
    ] {
        fabric.place(sim, loc, g.recvs.clone(), g.sends.clone(), g.id.clone());
        let g = g.clone();
        fabric.wire_done(sim, ComputeType::IO, loc, move || g.is_done());
    }

    let pmu_names = [
        "PMU0", "PMU1", "PMU2", "PMU3", "PMU4", "PMU5", "PMU6", "PMU7",
    ];
    let pmu_locs = [
        (1, 8),
        (7, 8),
        (4, 5),
        (8, 7),
        (5, 4),
        (3, 6),
        (5, 2),
        (3, 2),
    ];
    let mut pmu_groups = Vec::new();
    for (name, (x, y)) in pmu_names.into_iter().zip(pmu_locs) {
        let loc = Location { x, y };
        let g = Pmu3MetaCompute::build(sim);
        fabric.place(sim, loc, g.recvs.clone(), g.sends.clone(), g.id.clone());
        let g2 = g.clone();
        fabric.wire_done(sim, ComputeType::PMU, loc, move || g2.is_done());
        pmu_groups.push((name, g));
    }

    let mmu_names = ["MMU0", "MMU1", "MMU2", "MMU3"];
    let mmu_locs = [(1, 5), (5, 7), (1, 7), (3, 7)];
    let mut mmu_groups = Vec::new();
    for (name, (x, y)) in mmu_names.into_iter().zip(mmu_locs) {
        let loc = Location { x, y };
        let g = Matmul0Pre0Post::build(sim);
        fabric.place(sim, loc, g.recvs.clone(), g.sends.clone(), g.id.clone());
        let g2 = g.clone();
        fabric.wire_done(sim, ComputeType::MMU, loc, move || g2.is_done());
        mmu_groups.push((name, g));
    }

    // Built once from the same instruction list dispatch below consumes, so
    // the DAG manifest (node placement/config/targets) matches exactly what
    // actually got dispatched.
    let instrs = instructions();
    let dag = build_dag_manifest(&instrs);

    // `while (sys.decoder.hasMore) ... write_config(c, c.ready)`.
    for (name, ready, cfg) in instrs {
        println!("dispatching {name} (ready={ready})");
        fabric.dispatch(cfg, ready);
    }

    // `sys.sched_io.start(); sys.sched_compute.start(); ...`.
    fabric.start();

    let all_sids = [
        ("IO0", sid(0, ComputeType::IO)),
        ("IO1", sid(1, ComputeType::IO)),
        ("IO2", sid(2, ComputeType::IO)),
        ("PMU0", sid(0, ComputeType::PMU)),
        ("PMU1", sid(1, ComputeType::PMU)),
        ("PMU2", sid(2, ComputeType::PMU)),
        ("PMU3", sid(3, ComputeType::PMU)),
        ("PMU4", sid(4, ComputeType::PMU)),
        ("PMU5", sid(5, ComputeType::PMU)),
        ("PMU6", sid(6, ComputeType::PMU)),
        ("PMU7", sid(7, ComputeType::PMU)),
        ("MMU0", sid(0, ComputeType::MMU)),
        ("MMU1", sid(1, ComputeType::MMU)),
        ("MMU2", sid(2, ComputeType::MMU)),
        ("MMU3", sid(3, ComputeType::MMU)),
    ];
    let mut finished = false;
    for checkpoint in 0..4 {
        sim.run(5_000);
        finished = fabric.io_scheduler.is_finished()
            && fabric.cu_scheduler.is_finished()
            && fabric.mmu_scheduler.is_finished()
            && fabric.pmu_scheduler.is_finished();
        if finished {
            break;
        }
        print!("[cycle {}] resolved:", sim.cycle());
        for (name, sid) in &all_sids {
            let resolved = fabric.io_scheduler.try_resolve(*sid).is_some()
                || fabric.pmu_scheduler.try_resolve(*sid).is_some()
                || fabric.mmu_scheduler.try_resolve(*sid).is_some()
                || fabric.cu_scheduler.try_resolve(*sid).is_some();
            if resolved {
                print!(" {name}");
            }
        }
        println!();
        for (name, g) in &mmu_groups {
            let recv_lens: Vec<usize> = g.recvs.iter().map(|f| f.len()).collect();
            let send_lens: Vec<usize> = g.sends.iter().map(|f| f.len()).collect();
            println!(
                "  {name}: id={:?} is_done={} recvs={:?} sends={:?}",
                g.id.borrow(),
                g.is_done(),
                recv_lens,
                send_lens
            );
            if checkpoint == 0 {
                for f in &g.recvs {
                    if f.not_empty() {
                        println!("      recv item: {:?}", f.first());
                    }
                }
                for f in &g.sends {
                    if f.not_empty() {
                        println!("      send item: {:?}", f.first());
                    }
                }
            }
        }

        // Overwrite the trace log at the end of every checkpoint (not just
        // once at the end): the file on disk is then never more than one
        // checkpoint (5000 cycles, sub-second wall time) stale, so a manual
        // kill (Ctrl+C, or even `kill -9`) at any point still leaves a valid,
        // loadable partial log.
        if let Err(e) = write_log(TRACE_PATH, &dag, &tracer) {
            eprintln!("warning: failed to write {TRACE_PATH}: {e}");
        }
    }
    sim.run(1000); // `repeat (1000) noAction;` -- let the last burst settle fully.

    if let Err(e) = write_log(TRACE_PATH, &dag, &tracer) {
        eprintln!("warning: failed to write {TRACE_PATH}: {e}");
    }
    println!(
        "\nschedulers finished: {finished} (cycle {}, timed out means a PMU/MMU is stuck -- the same deadlock class Debugme.md describes)",
        sim.cycle()
    );
    println!(
        "trace log written to {TRACE_PATH} -- visualize with:\n  \
         python3 elasticy/tools/visualize.py {TRACE_PATH} -o packed_configs_viz.html"
    );

    let log = io_sink.printer_log.borrow();
    println!(
        "sink (config_14, StreamID{{2,IO}}) printer received {} message(s):",
        log.len()
    );
    for m in log.iter() {
        if let ChannelMessageBody::Inner((Data::Tile(t), st, end, t_st)) = &m.body {
            println!("  value={:?} stop={st} end={end} t_st={t_st}", t.vals);
        }
    }

    println!("\nMatmul (MMU) unit utilization (busy/idle cycles since each unit was configured, frozen once it finishes):");
    println!("  idle breakdown: no_weight = waiting on the B/weight pipeline, wait_operand = waiting on an A/C input, backpressure = output FIFO full");
    let mut total_busy = 0u64;
    let mut total_no_weight = 0u64;
    let mut total_wait_operand = 0u64;
    let mut total_backpressure = 0u64;
    for (name, g) in &mmu_groups {
        let (busy, no_weight, wait_operand, backpressure) = g.mm1_utilization_breakdown();
        let no_weight_after_start = g.mm1_idle_no_weight_after_first_compute();
        let no_weight_startup = no_weight - no_weight_after_start;
        let idle = no_weight + wait_operand + backpressure;
        let total = busy + idle;
        let pct = if total > 0 {
            100.0 * busy as f64 / total as f64
        } else {
            0.0
        };
        println!(
            "  {name}: busy={busy:>5} idle={idle:>5} (no_weight={no_weight:>4} [startup={no_weight_startup:>4} mid-run={no_weight_after_start:>4}] wait_operand={wait_operand:>4} backpressure={backpressure:>4}) total={total:>5} utilization={pct:>5.1}%"
        );
        total_busy += busy;
        total_no_weight += no_weight;
        total_wait_operand += wait_operand;
        total_backpressure += backpressure;
    }
    let total_idle = total_no_weight + total_wait_operand + total_backpressure;
    let grand_total = total_busy + total_idle;
    let grand_pct = if grand_total > 0 {
        100.0 * total_busy as f64 / grand_total as f64
    } else {
        0.0
    };
    println!(
        "  TOTAL: busy={total_busy:>5} idle={total_idle:>5} (no_weight={total_no_weight:>4} wait_operand={total_wait_operand:>4} backpressure={total_backpressure:>4}) total={grand_total:>5} utilization={grand_pct:>5.1}%"
    );

    println!(
        "\nWeight prefetch ring (WEIGHT_BUF_DEPTH=32) max occupancy observed per MMU (0 = never buffered even 1 spare tile):"
    );
    for (name, g) in &mmu_groups {
        println!("  {name}: max_ring_len={}", g.mm1_max_ring_len());
    }

    println!(
        "\nWeight-supply PMU diagnostics (PMU2 feeds MMU0's b_input directly; PMU3 feeds MMU1's; MMU2/MMU3 get theirs cascaded onward from MMU0/MMU1):"
    );
    for (name, idx) in [("PMU2", 2usize), ("PMU3", 3)] {
        let (_, g) = &pmu_groups[idx];
        let (avail, starved) = g.pmu1_store_input_availability();
        let store_total = avail + starved;
        let avail_pct = if store_total > 0 {
            100.0 * avail as f64 / store_total as f64
        } else {
            0.0
        };
        println!(
            "  {name} store side (data_in from IO1->Parallelize): input_available={avail:>5} ({avail_pct:>5.1}% of cycles) input_starved={starved:>5}"
        );
        let (busy, backpressure, loading, starved) = g.pmu1_readback_utilization();
        let rb_total = busy + backpressure + loading + starved;
        let busy_pct = if rb_total > 0 {
            100.0 * busy as f64 / rb_total as f64
        } else {
            0.0
        };
        println!(
            "  {name} read-back side (data_out -> MMU b_input, self_loop_repeat replay): busy={busy:>5} ({busy_pct:>5.1}%) idle_backpressure(mesh/MMU full)={backpressure:>5} idle_loading(self-loop token landed)={loading:>5} idle_starved(nothing stored yet to replay)={starved:>5}"
        );
    }

    println!("\nTest complete");
}

fn main() {
    run_encoder_smoke();
    let mut sim = Simulation::new();
    run_fabric(&mut sim);
}
