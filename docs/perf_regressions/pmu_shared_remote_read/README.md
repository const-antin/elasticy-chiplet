# Performance Regression: Unpipelined Multi-Neighbor PMU Remote Read (`BSV_PMU.bsv:11049-11065`)

## Why 2-Port Peak MBU + Operator-Level Gantt Is the Right Metric

On an 8×8 `GRID_N=4` chiplet array (2 off-chip read ports/chiplet = **128 rd/cc** aggregate peak):

$$\text{MBU}_{2\text{-port}} = \frac{100 \times \text{total\_rd\_grants}}{128 \times \text{exec\_cycles}}$$

For memory-bandwidth-bound LLM decode layers, off-chip read utilization measures how close end-to-end execution is to the physical HBM roofline. Pairing `MBU` with **on-chip `VC Interconnect` flits/CC** and an **Operator-Level Gantt Chart** immediately separates HBM-bound intervals from post-read compute/SRAM drain stalls.

## Measured Regression Across 3 Frontier Dense Decode Layers

| Model / Layer | `exec_cycles` | `rd_grants` | 2-Port MBU | Peak Read-Phase MBU | `neighbor_store_tiles` | Neighbor-PMU Drain Rate |
|---|---:|---:|---:|---:|---:|---|
| **`mimo26_flash / global_dense`** (`final4`) | `119,233` | `1,156,916` | **7.58%** | **94.9%** (`1.2k..10.2k`, 100% peak) | `756,296` (**92.3%**) | `4 flits / 19-29 cc` (`0.21 fl/cc`); `c13` `2 flits / 22 cc` (`0.091 fl/cc`) |
| **`glm53_flash / kda_dense`** (`final4`) | `170,034` | `1,169,827` | **5.37%** | **99–100%** (`2k..8k`, 97.4% by `12.3k`) | `954,394` (**75.1%**) | `2 flits / 22-26 cc` (`156 cc/out_tile` zero-jitter on `mlp.down_proj`) |
| **`minimax_m3 / dense`** (`final`) | `161,077` | `1,317,187` | **6.39%** | **98–100%** (`2k..9.2k`, 96.9% by `12.3k`) | `943,145` (**89.2%**) | `0.30 fl/cc` median across `251/320` `HPrivate` bursts |

## Hardware Root Cause (`hardware/src/SMU/BSV_PMU.bsv:11049-11065`)

1. `QueuedIOPrefetch` prefetches future-phase weight matrices (`O`, `Gate`, `Up`, `Down`) at `100%` MBU during `cc=1,200..10,240`, overflowing each IO tile's 128-set local PMU and spilling **75%–92%** of buffered weight tiles across multiple neighbor PMUs (`request_shared_remote`, `BSV_PMU.bsv:11475`).
2. When downstream MMUs later drain those spilled weights, `rule shared_remote_read` (`BSV_PMU.bsv:11049-11065`) enforces a **strict single-destination in-order FIFO guard**:
   ```bsv
   && ((shared_issue==shared_captured && !shared_expected.notEmpty)
       || (shared_expected.notEmpty
           && sharedRemoteAddress(shared_issue).x==shared_expected.first.x
           && sharedRemoteAddress(shared_issue).y==shared_expected.first.y))
   ```
3. Because spilled pages are allocated across multiple neighbor PMUs, **every 4-tile page switch to a different neighbor `(x, y)` drains all in-flight NoC requests (`!shared_expected.notEmpty`)**, paying a full `9–25` cycle round-trip stall and collapsing `1.00 flit/cc` streaming to **`0.09–0.30 flits/cc` (5×–11× slowdown)**.

## Before Evidence

![Before MBU and Operator Gantt — mimo26_global_dense](mimo26_global_dense_before_mbu_gantt.png)

![Before Cycle-Accurate PMU Stall Proof — mimo26_global_dense](mimo26_global_dense_before_pmu_stall.png)

![Before MBU and Operator Gantt — glm53_kda_dense](glm53_kda_dense_before_gantt_mbu.png)

## Standalone Reproduction

```bash
python3 scripts/reproduce_pmu_shared_remote_read_regression.py
```
