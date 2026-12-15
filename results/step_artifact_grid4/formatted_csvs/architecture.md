# Elasticy Architectural Parameters (`monolithic-n4-2x2`)

All placed & routed simulations in this folder target the single-chiplet `monolithic-n4-2x2` Elasticy configuration (`chiplet-main` @ `f571accb9`).

## Chip & Fabric Topology
- **Design**: `monolithic-n4-2x2` (`mode: non-chiplet`, 1 chiplet, composite `GRID_N=4`)
- **Physical Grid**: **10 × 9** array (90 grid sites), partitioned into 2×2 DAM simulation contexts (`col_widths: [5, 4]`, `row_heights: [5, 5]`, unthrottled on-chip seams, 484 directed channels)
- **Unit Composition**:
  - **16 MMUs** (`Reconfigurable_MATMUL_2BUF_1BUF`)
  - **16 CUs** (`Reconfigurable_COMPUTE_DIRECT`)
  - **36 PMUs** (`Reconfigurable_PMU_3META_COMPUTE`)
  - **12 IO** units (`Reconfigurable_IO_3META_PMU` / `Reconfigurable_IO_3META`, along top, left, and bottom edges)
  - **10 Rsv** (reserved corner/edge sites)

## Internal Group Definitions (`hardware/src/SCU/Groups/`)
Every tile/group exposes `NUM_PORTS = 4` interconnect ports (`recvs` / `sends`) with zero-copy internal FIFO-vector handoff between stages:

| Group Type | RTL Module | Count (`n4`) | Internal Pipeline Stages | Notes |
|---|---|---:|---|---|
| **MMU Group** | `Reconfigurable_MATMUL_2BUF_1BUF` | 16 | **PMU → PMU → MatmulUnit → Compute → PMU** (5 stages) | Two embedded input buffer PMUs, 16×16 hardware tile `MatmulUnit`, trailing scalar/elementwise `Compute`, and output/accum buffer `PMU` (local on-chip storage only; no off-chip spill). |
| **CU Group** | `Reconfigurable_COMPUTE_DIRECT` | 16 | **Compute → Compute → Meta** (3 stages) | Two chained scalar/vector ALU `Compute` stages (elementwise ops, reductions, exp, div, mul, etc.) plus one trailing `Meta` unit for stream control. |
| **PMU Group** | `Reconfigurable_PMU_3META_COMPUTE` | 36 | **PMU → Meta → Meta → Meta → Compute** (5 stages) | Full Pattern Memory Unit (1,024 local tile frames; `TOTAL_VP_SPACE = 1,152`) with 2D-mesh BFS spill/neighbor links, PMU NoC overlay, and off-chip credit interface, followed by 3 `Meta` stream-control stages and 1 `Compute` stage. |
| **IO Group** | `Reconfigurable_IO_3META_PMU` / `Reconfigurable_IO_3META` | 12 | **IOUnit → Meta → Meta → Meta (+ PMU)** (4–5 stages) | Off-chip DMA read/write `IOUnit` gated by the chip-wide off-chip credit arbiter, followed by 3 `Meta` stream-control stages (plus local `PMU` in the `IO_3META_PMU` variant). |

## Off-Chip Memory Bandwidth (1 GHz Reference)
- **Arbitration**: single chip-wide off-chip credit pool (`refill_period = 1` cycle)
- **Read Bandwidth**: **2 read credits/cycle** (`DAM_OFFCHIP_READ_REFILL=2`) = **1,024 B/cycle** (**1.024 TB/s @ 1 GHz**, 512 B per 16×16 BF16 hardware tile)
- **Write Bandwidth**: **1 write credit/cycle** (`DAM_OFFCHIP_WRITE_REFILL=1`) = **512 B/cycle** (**512 GB/s @ 1 GHz**)
- **Aggregate Off-Chip Bandwidth**: **1,536 B/cycle** (**1.536 TB/s @ 1 GHz**)

## Simulation & Placement Settings
- **Backend**: Cycle-accurate placed & routed Bluesim via DAM (`--elasticy-backend dam`, `--dam-scalar-bits 1`, `DAM_MOCK_TENSOR_READS=1`, `DAM_MOCK_TENSOR_WRITES=1`)
- **PMU Init Exclusion**: `DAM_MIN_START_CYCLE=1200` (`start_cycle=1200`, excluding the 1,152-cycle PMU `TOTAL_VP_SPACE` reset initialization)
- **Frequency Assumption (CSVs)**: **1 GHz** (`1 cycle = 1 ns = 1e-6 ms`)
- **Placed & Routed Footprint per Workload** (all 1 execution phase, 0 congestion):
  - `single_linear`: 4 STeP ops, `WL = 5`
  - `two_linear`: 8 groups (4 MMU + 4 IO), `WL = 14`
  - `gated_mlp`: 10 STeP ops (no SiLU), `WL = 18`
  - `attention_core`: 9 groups (`RepeatRef` for `ExpandRef`), `WL = 37`
