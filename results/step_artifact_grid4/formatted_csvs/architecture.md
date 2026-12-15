# Elasticy Architectural Parameters (`monolithic-n4-2x2`)

All placed & routed simulations in this folder target the single-chiplet `monolithic-n4-2x2` Elasticy configuration (`chiplet-main` @ `f571accb9`).

## Chip & Fabric Topology
- **Design**: `monolithic-n4-2x2` (`mode: non-chiplet`, 1 chiplet, composite `GRID_N=4`)
- **Physical Grid**: **10 × 9** array (90 grid sites), partitioned into 2×2 DAM simulation contexts (`col_widths: [5, 4]`, `row_heights: [5, 5]`, unthrottled on-chip seams, 484 directed channels)
- **Unit Composition**:
  - **16 MMUs** (Matrix Multiply Units, 16×16 hardware tile granularity)
  - **16 CUs** (Compute / Vector Units)
  - **36 PMUs** (Pattern Memory Units, 1,024 local tile frames per PMU; `TOTAL_VP_SPACE = 1,152`)
  - **12 IO** units (along top, left, and bottom edges)
  - **10 Rsv** (reserved corner/edge sites)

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
