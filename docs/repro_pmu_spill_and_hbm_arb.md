# Repro: PMU Neighbor-Spill Read-Back Cliff, Greedy HBM Prefetch Starvation, and Duplicate Neighbor Eviction Panic

Base commit: `chiplet/chiplet-main` (`0e5ff82a6`).

## Observed Failures / Regressions on 8×8 Placed `elasticy-dam` (`GRID_N=4`, DeepSeek V4.1 Flash)

1. **4.43× Neighbor-Spill Read-Back Throughput Cliff (`BSV_PMU.bsv:7071, 11050`)**:
   - On `L0_v11` (`chip_0`, `RMU[6,0]`, `IO (5,0) W_qb -> MMU (5,1)`):
     - Local SRAM (`tiles #5..#1,023`, `cc=10,480..11,521`): **`1,019` tiles / `1,019` cc = `1.000` tile/cc**.
     - Neighbor Spill (`tiles #1,024..#2,560`, `cc=11,521..18,335`): **`1,537` tiles / `6,815` cc = `0.226` tiles/cc** (`4.43×` slowdown).
   - Root cause: `sharedReadSlots = 4` limits in-flight remote reads to 4 across `15–27` cc neighbor-mesh RTT (`4 / 18 ≈ 0.22` tiles/cc), and `vpLocSamePage(...)` forces a full RTT stop-and-wait drain at every 8-tile page boundary.

2. **9,236-Cycle Critical-Path HBM Starvation (`OffChipCredit.bsv` / `ChipletReadFabric.bsv`)**:
   - Greedy speculative prefetchers (`W_qb` with `1,000+` buffered tiles) tie with starving critical-path readers (`W_qa` with `0` buffered tiles) in round-robin HBM arbitration, delaying `W_qa -> qr` arrival on `chip_0` until `cc=10,015..10,471` (`9,236` cc idle stall).

3. **Duplicate Neighbor Eviction Membership Panic (`BSV_PMU.bsv:4439, 10992`)**:
   - On `L1_v11` (`chip_36`, `cc=14,961`), `phase5_noc_receive_store` unconditionally updates `hosted_page_progress` (even when `loc_map.kind != LOC_ONCHIP`) and re-enqueues `fifo_nbr_evict_insert` without checking `!prev_progress.complete`, triggering a fatal `duplicate neighbor eviction membership` abort.

## How to Reproduce / Measure

Run the streaming analyzer on any Placed `elasticy-dam` `chip_0.log`:

```bash
python3 scripts/repro_pmu_spill_and_hbm_arb.py /path/to/L0_v11/chip_0.log --rmu "RMU[6,0]"
```

## Fix Branch

See `fix/pmu-spill-readback-and-hbm-occ-arb` (keeps Neighbor Spill active for HBM prefetch, pipelines remote neighbor reads to `24` slots with `sharedLocalReadSlots = 4` + same-neighbor pipelining + `same_origin_oc` ordering guard, fixes `hosted_page_progress` monotonicity, and adds 4-tier demand-first `occ_tier` HBM arbitration in both `OffChipCredit.bsv` and `ChipletReadFabric.bsv`).
