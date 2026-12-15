# Notes on STeP Artifact Placed & Routed Evaluations (`monolithic-n4-2x2`)

> [!IMPORTANT]
> **Partial Fabric Utilization**: All runs in this folder that are **not** explicitly labeled `fullfabric` do **not** utilize the full Elasticy fabric (they map a single unsharded STeP graph instance onto a small subset of the `grid_n=4` 10×9 array). Consequently, their reported latency, throughput (`throughput_tflops`), and memory bandwidth utilization (MBU) are **not representative** of full Elasticy instances (either in terms of MBU or peak FLOP/s).

## Configuration Summary
- **Design**: `monolithic-n4-2x2` (1 chiplet, composite `grid_n=4` 10×9 grid, 2×2 DAM Bluesim fabric)
- **Off-chip credits**: `2` read credits/cycle, `1` write credit/cycle (`refill_period=1`)
- **PMU initialization**: excluded via `DAM_MIN_START_CYCLE=1200` (`start_cycle=1200`)
- **Attention Core note**: uses `RepeatRef(ref=K)` as the exact semantic equivalent of `ExpandRef` (which is currently unimplemented in the Elasticy compiler's `downtiler`/`eliminate_streamify`).
- **Extrapolated points (`extrapolated=TRUE`)**: derived from exact steady-state linear fits (0-cycle residual on the measured points) for runs exceeding the 600 s DAM wall-clock timeout.
