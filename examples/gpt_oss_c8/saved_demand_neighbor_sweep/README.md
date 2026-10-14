# Demand-shared neighbor sweep

## Current reproduction and validity

All **17/17 measurements are complete and audited**, including the matching local/Lagos baseline. Final tables and PNG/SVG plots are in `final_summary`. The terminal monitor stopped after its completion check.

These BS=1, ISL=131072 results measure one complete **full-attention layer** (`layer_index=1`, zero-based). GPT-OSS-120B alternates 128-token sliding-window and full attention: 18 layers of each across 36 layers. Sliding-window layers are not measured in this sweep. Do not treat these results as an average layer or multiply the full-attention timing by 36 as a whole-model latency estimate; measure or separately model both layer types. The workload manifest records the selected layer index; the model's `sliding_window=128` configuration field does not make this selected odd-index layer windowed.

The final experiment consists of **12 bandwidth points plus 5 fully pipelined latency points**. The old latency 2/4/8/16 results are superseded: their transport/credit capacity reduced throughput. Do not include them in the replacement latency comparison.

- Bandwidth series: grids 2×2, 4×4, 8×8; directed-side rates 1, 1/2, 1/4, 16/125; latency 1. Use `neighbor_sweep_128k_demand_shared`, except all four 4×4 points must come from `neighbor_sweep_128k_scheduler_fixed` after the waiting-order scheduler race fix.
- Replacement latency series: 8×8, side rate 1, latencies 1/2/4/8/16; root `neighbor_sweep_128k_pipelined_latency`. All five use identical boundary hardware provisioned for latency 16, including a fresh latency-1 baseline. Local runs 1/4/16; Lagos runs 2/8.
- The provisioned boundary has a 34-credit data window per VC, 34 credits per control class, 170 data FIFO slots across five VCs and 32 additional FIFO slots per control class. The host transport planes are fully pipelined. Connection bookkeeping remains **20 per physical link**.
- Three real Bluesim workers across two hops pass full-rate and stalled-receiver tests at all five latencies, with matching local/Lagos results. Evidence and exact source hashes are in `pipelined-latency-validation`. These focused tests do not substitute for full-layer completion.
- Lagos also runs a latency-1 cross-host check under `neighbor_sweep_128k_pipelined_crosscheck`; this is validation, not an additional sweep point. It must match the local baseline cycles and read count.

Launch and build commands are captured in `pipelined-latency-validation/orchestration`. `scripts/run_pipelined_latency_sweep.py` verifies the hardware-test source hashes before building; provision the replacement model with `--boundary-pipeline-latency 16`. The Lagos PATH must include both the patched BSC compiler directory and the original BSC distribution bin directory (for `bluetcl`). Native artifacts are rebuilt on each host.

After each audited completion, run `scripts/extract_full_run_mbu.py --point POINT`. Sync status, hardware report, output-completion audit, and `full-run-mbu.json` files from Lagos. Collect using `scripts/collect_pipelined_neighbor_sweep.py` with separate `--bandwidth-root` and `--latency-root` arguments, `--crosscheck-root` pointing to the cross-host root, and `--require-complete` for final publication. This requires all 17 audited measurements, all 17 memory-utilization values, and the matching cross-host baseline. `scripts/plot_pipelined_neighbor_sweep.py SUMMARY --output DIRECTORY` renders PNG/SVG charts; pending values remain TBD. Matplotlib is required.

Full-run utilization counts external read credits over execution cycles × chiplets × 1 credit/cycle/chiplet, including metadata, padding and execution gaps. It excludes configuration and the quiet completion tail. These are synthetic-payload control/address/timing measurements, not numerical or byte-accurate HBM measurements.

The terminal monitor checks both hosts every 900 seconds and extracts missing utilization measurements. It never starts, stops or restarts jobs. Current process identities and scripts are archived under orchestration; PIDs are historical provenance, not commands to reuse.

## Portable replay from this committed snapshot

Use this commit and its pinned STeP submodule. Historical source patches and host-specific launchers in the archives are provenance; do not apply those patches over this snapshot. See `examples/gpt_oss_c8/README.md` for Python 3.11, Rust, protoc, BSC and C++ prerequisites. The patched compiler and its original distribution bin directory (including `bluetcl`) must be on PATH. Set `BSC` and `CXX` for the current machine. Native binaries are rebuilt locally; no original host paths or prebuilt models are required.

Verify every archived evidence file and every frozen workload file:

```sh
python scripts/prepare_neighbor_sweep_archive.py
```

In a fresh checkout, restore the exact encoded workloads (refuses to overwrite existing paths):

```sh
python scripts/prepare_neighbor_sweep_archive.py --output example/out
```

Reproduce all 12 bandwidth points with the default latency-1 boundary hardware. Use a new results directory and leave `DAM_PREBUILT_MODELS` unset so the backend selects/builds matching native models:

```sh
for grid in 2 4 8; do
  for rate in 1-1 1-2 1-4 16-125; do
    DAM_LOCAL_MEMORY_READ_TILES=1 python scripts/run_neighbor_decode_sweep.py \
      --point "g${grid}_bw${rate}_lat1" \
      --source "example/out/neighbor_sweep_128k_g${grid}_streaming_masks" \
      --results example/out/replay_bandwidth
  done
done
```

Reproduce all five latency points using one freshly built fixed-capacity model (no seed cache required):

```sh
python scripts/run_pipelined_latency_sweep.py \
  --results example/out/replay_pipelined_latency \
  --validation-root examples/gpt_oss_c8/saved_demand_neighbor_sweep/pipelined-latency-validation \
  --latencies 1 2 4 8 16 --jobs 12
```

The latency launcher checks the production source hashes against the saved two-hop Bluesim normal/stalled-receiver gate. To rerun that gate itself, run `tests/run_dam_registered_edge.py --chiplets 3` and repeat with `--stall-data`, using separate `--build-dir` paths and the same BSC toolchain. Run the latency-1 point on a second host with the same checkout to reproduce the cross-host comparison. Original expected cycles and traffic for every point are in `final_summary/summary.json`; the two latency-1 baselines belong to separate controlled series.

After each replay point passes, extract its full-run MBU with `scripts/extract_full_run_mbu.py --point POINT`. These measurements include all read requests and use each grid's own memory-port budget. The final JSON/CSV, output/End and KV-address audits, pipeline tests, and source hashes are committed here. Full raw simulation logs are regenerated by replay, not bundled.

## Recreate the requested plots

With matplotlib installed, from the repository root:

```sh
python scripts/plot_neighbor_rooflines.py \
  --summary examples/gpt_oss_c8/saved_demand_neighbor_sweep/final_summary/summary.json \
  --output examples/gpt_oss_c8/saved_demand_neighbor_sweep/final_summary
```

This creates `roofline-bandwidth` and `roofline-hop-latency` as PNG, SVG and PDF, plus `roofline-data.json` containing the denominators and all plotted values. The bandwidth axis varies **inter-chiplet bandwidth**, not local HBM bandwidth. Local memory is fixed at one tile/cycle/chiplet (512 bytes per tile under the BF16-equivalent interpretation).

Solid curves show measured read-port utilization, including padding, auxiliary traffic and metadata. Dashed curves show useful BF16 read efficiency: analytical unpadded weight, historical KV and input bytes divided by aggregate BF16-equivalent memory bandwidth and observed cycles. Writes are excluded from both read metrics. The analytical minimum assumes one read per required element and no temporary spills. The earlier approximately 11.45K-cycle estimate used MXFP4 expert weights; the uniform-BF16 full-layer ideal is approximately 15.91K cycles on 64 chiplets. Neither curve is a BF16 numerical hardware-validation claim.

## Original launch history (superseded where noted above)

Fresh results: `example/out/neighbor_sweep_128k_demand_shared`. Earlier sweep roots use the superseded allocator and must not be mixed into these results. All affected old jobs were aborted.

Each directed chiplet side has one shared credit pool, replenished by the configured credits/period and capped at one batch. Round-robin grants distribute it among requesting channels. Unallocated credits remain available between replenishments. A continuously active single channel can use the full side budget; simultaneous continuously requesting channels share fairly. This is a burst-capable rate budget, not evenly spaced fractional pacing. Existing held grants remain valid until consumed.

Real Bluesim and Rust agree on all 9,009 grant/transfer records. At 16/125 tiles/cycle, tests measure 128 transfers per 1,000 cycles: 128 with one channel, 64 each with two, 32 each with four. Rate tests and backend tests are saved alongside the log.

The 13 full-layer points cover grids 2,4,8 with side bandwidths 1,1/2,1/4,16/125 at latency 1, plus grid 8 bandwidth 1 latency 2. Context is 131072, C=8, grid_n=4, regular PMUs, expert EP=1. Local external-memory bandwidth remains 1 tile/cycle/chiplet. Connection tables remain bounded at 20 per physical link.

Hardware runs use synthetic payloads to measure control, address coverage and timing; they are not numerical validation. All three workloads include the bounded-mask lowering correction. The archive freezes encoded workloads, repository revisions and source patches; its internal manifest verifies every archived file. Launchers capture host assignment and explicit native-node selections. Native chiplet node hardware is unchanged: the changed external fabric allocator is rebuilt into the DAM driver and independently tested against production BSV. Native binaries/toolchains are dependencies, not bundled in the archive.

Lagos runs all grid-2/grid-4 points and grid-8 latency-1 bandwidths 1,1/2,1/4. The local queue runs grid-8 bandwidth 16/125 latency 1, then bandwidth 1 latency 2. Create Lagos external-assignments.json reserving those two local points before starting its queues. Launchers use exclusive queue files to prevent duplicate launches; use a fresh output directory for another reproduction.

The new full-layer sweep is in progress; no final timings are asserted here. Collect only this fresh result root and its remote mirror, then require all 13 audited completions.

Two initial launches (grid 2 bandwidth 1/4 and grid 8 bandwidth 1) failed before simulation because concurrent writers briefly exposed an empty manifest. The frozen runner now locks manifest creation and publishes it atomically. `recover_lagos_launches.py` retries grid 2 immediately and grid 8 after its existing queue finishes, preserving concurrency limits. Original launch failure logs remain in the result root.
