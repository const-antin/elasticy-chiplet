//! Diagnostic variant of [`packed_configs`](../packed_configs.rs): identical
//! 15-config program, except `config_2`/`config_3`/`config_4`/`config_5`
//! (PMU0-3, the *input-side* `PMU_3META_COMPUTE` stage) each retarget their
//! `Bufferize`'s data output (`data_output_idx`) -- the same port that used
//! to route straight to the GEMM/MMU target -- to a brand-new, dedicated
//! [`MetaChain3`] node instead, one per PMU (`config_15`-`config_18`), whose
//! sole job is hosting a [`Mu::Printer`] on `mu1`. The printer is *not*
//! co-located with the PMU anymore: it's a separate physical node, reached
//! over the mesh via the PMU's own `targets`/`Egress` path, exactly like any
//! other downstream consumer. `MetaChain3` is the right group for this: its
//! `Ingress` feeds `mu1` directly with no gating `IoUnit`/`MemoryUnit` stage
//! in front (unlike `Io3Meta`'s `io1`, which -- being address-generator-only
//! -- never forwards data when unconfigured), so a lone `mu1: Printer` node
//! can receive external data and log it with nothing else configured.
//!
//! A `Printer` is a terminal sink (`elasticy::elements::meta::MetaUnit`'s
//! `Cfg::Printer` arm logs into `printer_log` and never re-enqueues), so this
//! deliberately cuts PMU0-3's data off from ever reaching MMU0-3 -- trading
//! away the rest of the pipeline's progress in order to capture and print
//! exactly what those 4 PMUs emit. Useful for sanity-checking that stage in
//! isolation, independent of the GEMM-cascade deadlock the plain
//! `packed_configs` example hits (see its module doc / `Debugme.md`).
//!
//! Run with:  cargo run -p elasticy --example packed_configs_pmu_printers

use bsv_runtime::Simulation;
use elasticy::configs::{
    ArLinearConfig, BufferizeConfig, DeparallelizeConfig, FragReader, FragmentCodec,
    GemmNodeConfig, ParallelConfig, ParallelMode, ParallelizeConfig, PrinterConfig,
    ReconfigurableAnyConfig, ReconfigurableIoUnitConfig, ReconfigurableMatmulUnitConfig as Mm,
    ReconfigurableMetaUnitConfig as Mu, SchedulableConfig,
};
use elasticy::fabric::Fabric;
use elasticy::groups::{
    Io3Meta, Io3MetaConfig, Matmul0Pre0Post, Matmul0Pre0PostConfig, MetaChain3, MetaChain3Config,
    Pmu3MetaCompute, Pmu3MetaComputeConfig,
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
// Parallelize into one PMU pair. Unchanged from `packed_configs`.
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
// PMU_3META_COMPUTE (input side): same 4 Bufferize units as `packed_configs`,
// but each now prints (and drops) its data output instead of forwarding it
// on to the GEMM target -- `input_idx` matches `pmu1`'s own `data_output_idx`
// exactly, so this taps the same port that used to carry the real traffic,
// without disturbing the self-loop token port (`token_output_idx`), which
// keeps passing through unclaimed as before.
// ---------------------------------------------------------------------------

fn config_2() -> Pmu3MetaComputeConfig {
    let mut targets = [None; NUM_PORTS];
    targets[1] = Some(gport(0, ComputeType::PMU, 1));
    targets[3] = Some(gport(0, ComputeType::MU, 0)); // -> dedicated printer node (config_15)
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
        mu1: None, // printer no longer co-located: data flows out via targets[3] instead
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
    targets[2] = Some(gport(1, ComputeType::MU, 0)); // -> dedicated printer node (config_16)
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
        mu1: None, // printer no longer co-located: data flows out via targets[2] instead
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
    targets[1] = Some(gport(2, ComputeType::MU, 0)); // -> dedicated printer node (config_17)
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
        mu1: None, // printer no longer co-located: data flows out via targets[1] instead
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
    targets[1] = Some(gport(3, ComputeType::MU, 0)); // -> dedicated printer node (config_18)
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
        mu1: None, // printer no longer co-located: data flows out via targets[1] instead
        mu2: None,
        mu3: None,
        cu1: None,
        placement: Some(Location { x: 8, y: 7 }),
        order_index: 0,
    }
}

// ---------------------------------------------------------------------------
// MATMUL_0PRE_0POST: unchanged from `packed_configs`, but will now never
// receive anything (PMU0-3's data no longer reaches them) -- kept so the
// program's shape (placements/targets/DAG) is identical for comparison.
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
// PMU_3META_COMPUTE (output side) + the sink: unchanged from `packed_configs`
// (and, as there, will never receive anything in this variant).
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

// ---------------------------------------------------------------------------
// Dedicated printer nodes: one bare MetaChain3 per PMU0-3, each just a
// Printer on mu1. Reached over the mesh via PMU0-3's own targets/Egress --
// same delivery path any other downstream consumer (e.g. an MMU) would use.
// ---------------------------------------------------------------------------

fn config_15() -> MetaChain3Config {
    MetaChain3Config {
        id: sid(0, ComputeType::MU),
        targets: [None; NUM_PORTS],
        mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
        mu2: None,
        mu3: None,
        placement: Some(Location { x: 0, y: 8 }),
        order_index: 0,
    }
}

fn config_16() -> MetaChain3Config {
    MetaChain3Config {
        id: sid(1, ComputeType::MU),
        targets: [None; NUM_PORTS],
        mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
        mu2: None,
        mu3: None,
        placement: Some(Location { x: 8, y: 8 }),
        order_index: 0,
    }
}

fn config_17() -> MetaChain3Config {
    MetaChain3Config {
        id: sid(2, ComputeType::MU),
        targets: [None; NUM_PORTS],
        mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
        mu2: None,
        mu3: None,
        placement: Some(Location { x: 4, y: 6 }),
        order_index: 0,
    }
}

fn config_18() -> MetaChain3Config {
    MetaChain3Config {
        id: sid(3, ComputeType::MU),
        targets: [None; NUM_PORTS],
        mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
        mu2: None,
        mu3: None,
        placement: Some(Location { x: 8, y: 6 }),
        order_index: 0,
    }
}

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
        (
            "config_15",
            false,
            ReconfigurableAnyConfig::MetaChain3(config_15()),
        ),
        (
            "config_16",
            false,
            ReconfigurableAnyConfig::MetaChain3(config_16()),
        ),
        (
            "config_17",
            false,
            ReconfigurableAnyConfig::MetaChain3(config_17()),
        ),
        (
            "config_18",
            false,
            ReconfigurableAnyConfig::MetaChain3(config_18()),
        ),
    ]
}

fn run_encoder_smoke() {
    let instructions = instructions();
    println!("== Phase 1: InstructionEncoder smoke ==");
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
        "\ntouched all configs (0..19) -- {total_fragments} total fragments encoded/decoded\n"
    );
}

fn run_fabric(sim: &mut Simulation) {
    println!(
        "== Phase 2: ModernHeteroSystemTest (PMU0-3's data diverted to standalone printer nodes) =="
    );

    const TRACE_PATH: &str = "packed_configs_pmu_printers_trace.json";
    let tracer = Tracer::new();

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

    let printer_names = [
        "PMU0_printer",
        "PMU1_printer",
        "PMU2_printer",
        "PMU3_printer",
    ];
    let printer_locs = [(0, 8), (8, 8), (4, 6), (8, 6)];
    let mut printer_groups = Vec::new();
    for (name, (x, y)) in printer_names.into_iter().zip(printer_locs) {
        let loc = Location { x, y };
        let g = MetaChain3::build(sim);
        fabric.place(sim, loc, g.recvs.clone(), g.sends.clone(), g.id.clone());
        let g2 = g.clone();
        fabric.wire_done(sim, ComputeType::MU, loc, move || g2.is_done());
        printer_groups.push((name, g));
    }

    let instrs = instructions();
    let dag = build_dag_manifest(&instrs);

    for (name, ready, cfg) in instrs {
        println!("dispatching {name} (ready={ready})");
        fabric.dispatch(cfg, ready);
    }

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
        ("PMU0_printer", sid(0, ComputeType::MU)),
        ("PMU1_printer", sid(1, ComputeType::MU)),
        ("PMU2_printer", sid(2, ComputeType::MU)),
        ("PMU3_printer", sid(3, ComputeType::MU)),
    ];
    let mut finished = false;
    for _checkpoint in 0..4 {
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

        if let Err(e) = write_log(TRACE_PATH, &dag, &tracer) {
            eprintln!("warning: failed to write {TRACE_PATH}: {e}");
        }
    }
    sim.run(1000);

    if let Err(e) = write_log(TRACE_PATH, &dag, &tracer) {
        eprintln!("warning: failed to write {TRACE_PATH}: {e}");
    }
    println!(
        "\nschedulers finished: {finished} (cycle {}; PMU4-7/MMU0-3/sink are expected to never \
         finish in this variant -- their data was diverted to standalone printer nodes upstream)",
        sim.cycle()
    );
    println!(
        "trace log written to {TRACE_PATH} -- visualize with:\n  \
         python3 elasticy/tools/visualize.py {TRACE_PATH} -o packed_configs_pmu_printers_viz.html"
    );

    for (name, g) in &printer_groups {
        let log = g.printer_log.borrow();
        println!(
            "\n{name} (dedicated node) received {} message(s):",
            log.len()
        );
        for m in log.iter() {
            match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), st, end, t_st)) => {
                    println!("  value={:?} stop={st} end={end} t_st={t_st}", t.vals);
                }
                other => println!("  non-tile message: {other:?}"),
            }
        }
    }

    println!("\nTest complete");
}

fn main() {
    run_encoder_smoke();
    let mut sim = Simulation::new();
    run_fabric(&mut sim);
}
