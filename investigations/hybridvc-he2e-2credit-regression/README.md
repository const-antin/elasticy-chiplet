# Performance Regression: HybridVC `HE2E` 2-Credit Starvation & Private-VC Hoarding

## Summary
On placed 8×8 `GRID_N=4` multi-phase workloads (`step5_preview / sliding_dense` and `minimax_m3 / dense`), **99.5% of off-chip HBM reads complete by `cc=12,288` at 99.8%–100.0% 2-port MBU (`128 rd/cc`)**, yet execution stretches to **49,148–161,077 cycles** (**18.34% / 6.39% MBU**), spending **20,000+ consecutive cycles at `0.08 flits/cc` across all 64 chiplets**.

## Why 2-Port MBU + Operator-Level Gantt + Flits/CC Is the Right Metric
- **2-Port Normalized MBU** = `100 * rd_grants / (128 * exec_cycles)` (`2 rd/cyc/chiplet × 64 chiplets = 128 rd/cyc` peak) measures end-to-end chiplet memory-bandwidth efficiency across the full decode layer.
- Measuring peak read-window MBU alone is misleading: `step5_sliding_dense` hits **100.0% MBU** during `cc=2,048..8,192`, yet overall layer MBU is **18.34%** because of a 35k-CC on-chip transport tail.
- Pairing **2-Port MBU** with **On-Chip Flits/CC** and an **Operator-Level Gantt Chart** immediately isolates single-stream interconnect stalls (`0.08 flits/cc` for 20,480 CCs on `chip_49 (16,63)`) from compute or HBM bottlenecks.

## Root Cause (RTL + Live Bluesim Trace Proof)
1. **`hardware/src/Interconnect/HybridVCTypes.bsv:8,11,46`:** `HYBRID_DATA_VCS = 5`, `HYBRID_E2E_VCS = 1` → only **`HybridPrivateVCs = 4`** private VCs per directed link.
2. **`hardware/src/Interconnect/HybridVCProtocol.bsv:9,55,92,268,284` & `hardware/src/System/HybridSystemFabric.bsv:70`:**
   - `HybridVCDestinationEndpoint.bsv:84` **already allocates a 24-slot payload FIFO** (`HYBRID_DESTINATION_SLOTS = 24`).
   - However, `HybridVCProtocol.bsv:9` defines `typedef UInt#(2) HybridCredit;` and hardcodes a **2-slot credit bound** (`if (balance > 2)`, `if (n > 2)`, `if (pending > 2)`, `if (wide_window > 2)`), and `HybridSystemFabric.bsv:70` passes `min(2, valueOf(HybridDestinationSlots))`.
3. **Eager-Open Private-VC Hoarding Priority Inversion:**
   - In `step5_sliding_dense`, `order_index=0` has **`1,976` directed XY edges with `>4` concurrent connections** (up to **12**).
   - On `chip_49`, Q-weight stream `config_142` (`SP0 ctx=10`, `(10,69)->(16,63)`, **12 hops**, **3,072 tiles**) shares edge `(16,67)->(16,66)` with **10 concurrent `order_index=0` connections**, including **6 future-phase `SP1` configs** (`config_593/1311/2848/3929/3949`, `ctx=31,32,36`) that received `order_index=0` on tiles unused in `SP0`, plus downstream `ctx=30` (`config_2553`).
   - Those idle downstream/future-phase connections grab all 4 Private VCs at `cc=1,200` and hold them until `config_142` finishes, blocking `HRetry` upgrade.
   - Trace lock-in (`chip_49.log`, `cc=7,494..47,274`): `RMU[2,8]` emits **exact 2-tile bursts every 26 cycles** (`2 / 26 = 0.0769 flits/cc`, **13.0× slowdown**, matching `158 flits / 2048 CC = 0.0771 flits/cc` for 20 consecutive bins) → `46,035` cycles for ONE shard!
   - Identical pathology confirmed in `minimax_m3 / dense` (`20/320` large weight bursts locked at `2 / (2*H+4) = 0.080–0.105 flits/cc`: `o_proj` `chip_59` 20 CC/2 flits, `ffn_gate/up` `chip_19` 25 CC/2 flits, `ffn_down` `chip_22` 19 CC/2 flits).

## Before Figures
![Before MBU and Flits/CC](figures/before_step5_sliding_dense_mbu_flits.png)
![Before Operator-Level Gantt](figures/before_step5_sliding_dense_gantt.png)

## Reproduction
```bash
python3 investigations/hybridvc-he2e-2credit-regression/reproduce_hybridvc_he2e_regression.py \
  --out-dir investigations/hybridvc-he2e-2credit-regression/figures
```
